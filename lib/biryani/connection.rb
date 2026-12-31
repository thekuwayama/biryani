require_relative 'connection/pool'
require_relative 'connection/spawner'

module Biryani
  module SettingsID
    SETTINGS_HEADER_TABLE_SIZE      = 0x0001
    SETTINGS_ENABLE_PUSH            = 0x0002
    SETTINGS_MAX_CONCURRENT_STREAMS = 0x0003
    SETTINGS_INITIAL_WINDOW_SIZE    = 0x0004
    SETTINGS_MAX_FRAME_SIZE         = 0x0005
    SETTINGS_MAX_HEADER_LIST_SIZE   = 0x0006
  end

  # rubocop: disable Metrics/ClassLength
  class Connection
    CONNECTION_PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".freeze
    CONNECTION_PREFACE_LENGTH = CONNECTION_PREFACE.length
    DEFAULT_HEADER_TABLE_SIZE = 4_096
    INITIAL_CONNECTION_WINDOW_SIZE = 65_535
    LINGER_TIMEOUT = 5

    private_constant :CONNECTION_PREFACE, :CONNECTION_PREFACE_LENGTH, :DEFAULT_HEADER_TABLE_SIZE, :INITIAL_CONNECTION_WINDOW_SIZE,
                     :LINGER_TIMEOUT
    Ractor.make_shareable(CONNECTION_PREFACE)
    Ractor.make_shareable(CONNECTION_PREFACE_LENGTH)

    # @param spawner [Stream::Spawner, Stream::Pool]
    def initialize(spawner)
      @port = Ractor::Port.new
      @recv_done = false
      @streams_ctx = StreamsContext.new(spawner, @port)
      @encoder = HPACK::Encoder.new(DEFAULT_HEADER_TABLE_SIZE)
      @decoder = HPACK::Decoder.new(DEFAULT_HEADER_TABLE_SIZE)
      @send_window = Window.new(INITIAL_CONNECTION_WINDOW_SIZE)
      @recv_window = Window.new(INITIAL_CONNECTION_WINDOW_SIZE)
      @data_buffer = DataBuffer.new
      @settings = self.class.default_settings # Hash<Integer, Integer>
      @peer_settings = self.class.default_settings # Hash<Integer, Integer>
      @closed = false
    end

    # @param io [IO]
    def serve(io)
      err = self.class.read_http2_magic(io)
      unless err.nil?
        self.class.do_send(io, err.goaway(@streams_ctx.last_stream_id), true)
        return
      end

      self.class.do_send(io, Frame::Settings.new(false, 0, {}), true)

      recv_loop(io.clone)
      select_loop(io)
    rescue *PEER_CLOSED_ERRORS
      # peer has already closed the connection
    rescue StandardError => e
      puts e.backtrace
      Biryani.ignore_peer_closed do
        self.class.do_send(io, Frame::Goaway.new(@streams_ctx.last_stream_id, ErrorCode::INTERNAL_ERROR, 'internal error'), true)
      end
    ensure
      Biryani.ignore_peer_closed { io.close_write }
      @port.close
    end

    # @param io [IO]
    def recv_loop(io)
      r = Ractor.new(@port) do |port_|
        io_ = Ractor.recv
        Connection.recv_frames(io_, port_)
      ensure
        Biryani.ignore_peer_closed { io_&.close }
      end
      r.send(io, move: true)
    end

    # @param io [IO]
    def select_loop(io)
      loop do
        # After EOF, no frames arrive from the peer, so only half_closed_remote streams can still progress: by the handler's response.
        break if closed? || (@recv_done && @streams_ctx.none_half_closed_remote?)

        case @port.receive
        in :eof
          @recv_done = true
        in [:frame, obj]
          recv_dispatch(io, obj)
        in [:response, res, stream_id]
          handle_response(io, res, stream_id)
        end
      end
    end

    # @param io [IO]
    # @param obj [Object]
    #
    # @return [Array<Object>, Array<ConnectionError>, Array<StreamError>] frames or errors
    # rubocop: disable Metrics/AbcSize
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/PerceivedComplexity
    def recv_dispatch(io, obj)
      if Biryani.err?(obj)
        reply_frame = Biryani.unwrap(obj, @streams_ctx.last_stream_id)
        self.class.do_send(io, reply_frame, true)
        close if self.class.transition_stream_state_send(reply_frame, @streams_ctx)
      elsif obj.length > @settings[SettingsID::SETTINGS_MAX_FRAME_SIZE]
        self.class.do_send(io, Frame::Goaway.new(@streams_ctx.last_stream_id, ErrorCode::FRAME_SIZE_ERROR, 'payload length greater than SETTINGS_MAX_FRAME_SIZE'), true)
        close
      else
        do_recv_dispatch(obj).each do |frame|
          reply_frame = Biryani.unwrap(frame, @streams_ctx.last_stream_id)
          self.class.do_send(io, reply_frame, true)
          if reply_frame.f_type == FrameType::WINDOW_UPDATE && reply_frame.stream_id.zero?
            @recv_window.increase!(reply_frame.window_size_increment)
          elsif reply_frame.f_type == FrameType::WINDOW_UPDATE
            @streams_ctx[reply_frame.stream_id].recv_window.increase!(reply_frame.window_size_increment)
          end

          close if self.class.transition_stream_state_send(reply_frame, @streams_ctx)
          @data_buffer.delete(reply_frame.stream_id) if reply_frame.f_type == FrameType::RST_STREAM
        end
      end
    end
    # rubocop: enable Metrics/AbcSize
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/PerceivedComplexity

    # @param frame [Object]
    #
    # @return [Array<Object>, Array<ConnectionError>, Array<StreamError>] frames or errors
    def do_recv_dispatch(frame)
      receiving_continuation_stream_id = @streams_ctx.receiving_continuation_stream_id
      return [ConnectionError.new(ErrorCode::PROTOCOL_ERROR, "invalid frame type #{format('0x%02x', frame.f_type)} for stream identifier #{format('0x%02x', frame.stream_id)}")] \
        if !receiving_continuation_stream_id.nil? && (frame.stream_id != receiving_continuation_stream_id || frame.f_type != FrameType::CONTINUATION)

      if frame.stream_id.zero?
        handle_connection_frame(frame)
      else
        handle_stream_frame(frame)
      end
    end

    # @param frame [Object]
    #
    # @return [Array<Object>, Array<ConnectionError>, Array<StreamError>] frames or errors
    # rubocop: disable Metrics/CyclomaticComplexity
    def handle_connection_frame(frame)
      case frame.f_type
      when FrameType::DATA, FrameType::HEADERS, FrameType::PRIORITY, FrameType::RST_STREAM, FrameType::PUSH_PROMISE, FrameType::CONTINUATION
        [ConnectionError.new(ErrorCode::PROTOCOL_ERROR, "invalid frame type #{format('0x%02x', frame.f_type)} for stream identifier 0x00")]
      when FrameType::SETTINGS
        obj = self.class.handle_settings(frame, @peer_settings, @encoder, @streams_ctx)
        return [] if obj.nil?

        settings_ack = obj
        max_frame_size = @peer_settings[SettingsID::SETTINGS_MAX_FRAME_SIZE]
        [settings_ack] + @data_buffer.take!(@send_window, @streams_ctx, max_frame_size)
      when FrameType::PING
        obj = self.class.handle_ping(frame)
        return [] if obj.nil?

        ping_ack = obj
        [ping_ack]
      when FrameType::GOAWAY
        self.class.handle_goaway(frame)

        []
      when FrameType::WINDOW_UPDATE
        err = self.class.handle_connection_window_update(frame, @send_window)
        return [err] unless err.nil?

        max_frame_size = @peer_settings[SettingsID::SETTINGS_MAX_FRAME_SIZE]
        @data_buffer.take!(@send_window, @streams_ctx, max_frame_size) # return DATA Frames
      else
        # ignore UNKNOWN Frame

        []
      end
    end
    # rubocop: enable Metrics/CyclomaticComplexity

    # @param frame [Object]
    #
    # @return [Array<Object>, Array<ConnectionError>, Array<StreamError>] frames or errors
    # rubocop: disable Metrics/AbcSize
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/MethodLength
    # rubocop: disable Metrics/PerceivedComplexity
    def handle_stream_frame(frame)
      stream_id = frame.stream_id
      typ = frame.f_type
      return [ConnectionError.new(ErrorCode::PROTOCOL_ERROR, "invalid frame type #{format('0x%02x', typ)} for stream identifier #{format('0x%02x', stream_id)}")] \
        if [FrameType::SETTINGS, FrameType::PING, FrameType::GOAWAY].include?(typ)

      return [] if ignorable?(frame)

      max_streams = @settings[SettingsID::SETTINGS_MAX_CONCURRENT_STREAMS]
      send_initial_window_size = @peer_settings[SettingsID::SETTINGS_INITIAL_WINDOW_SIZE]
      recv_initial_window_size = @settings[SettingsID::SETTINGS_INITIAL_WINDOW_SIZE]
      obj = self.class.transition_stream_state_recv(frame, @streams_ctx, @data_buffer, stream_id, max_streams, send_initial_window_size, recv_initial_window_size)
      return [obj] if Biryani.err?(obj)

      ctx = obj
      case typ
      when FrameType::DATA
        obj = self.class.handle_data(stream_id, frame.data, @recv_window, @streams_ctx, @decoder)
        return [obj] if Biryani.err?(obj)

        obj # return WINDOW_UPDATE Frames
      when FrameType::HEADERS, FrameType::CONTINUATION
        err = self.class.handle_headers(frame, ctx, @decoder)
        return [err] unless err.nil?

        []
      when FrameType::PRIORITY
        # ignore PRIORITY Frame

        []
      when FrameType::PUSH_PROMISE
        # TODO

        []
      when FrameType::RST_STREAM
        self.class.handle_rst_stream(frame, ctx)
        @data_buffer.delete(stream_id)

        []
      when FrameType::WINDOW_UPDATE
        err = self.class.handle_stream_window_update(frame, @streams_ctx)
        return [err] unless err.nil?

        max_frame_size = @peer_settings[SettingsID::SETTINGS_MAX_FRAME_SIZE]
        @data_buffer.take!(@send_window, @streams_ctx, max_frame_size)
      end
    end
    # rubocop: enable Metrics/AbcSize
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/MethodLength
    # rubocop: enable Metrics/PerceivedComplexity

    # @param frame [Object]
    #
    # @return [Boolean]
    def ignorable?(frame)
      stream_id = frame.stream_id
      case frame.f_type
      when FrameType::PRIORITY
        # The PRIORITY frame can be sent on a stream in any state, including
        # "idle" or "closed".
        # https://datatracker.ietf.org/doc/html/rfc9113#section-6.3-7
        @streams_ctx[stream_id].nil?
      when FrameType::WINDOW_UPDATE, FrameType::RST_STREAM
        # An endpoint that sends a frame with the END_STREAM flag set or a
        # RST_STREAM frame might receive a WINDOW_UPDATE or RST_STREAM frame
        # from its peer in the time before the peer receives and processes the
        # frame that closes the stream.
        # https://datatracker.ietf.org/doc/html/rfc9113#section-5.1-7.14.4
        @streams_ctx.closed?(stream_id)
      else
        # Implementations MUST ignore and discard frames of unknown types.
        # https://datatracker.ietf.org/doc/html/rfc9113#section-4.1-4.4.1
        FrameType.unknown?(frame.f_type)
      end
    end

    # @param io [IO]
    # @param res [HTTP::Response]
    # @param stream_id [Integer]
    def handle_response(io, res, stream_id)
      ctx = @streams_ctx[stream_id]
      # The RST_STREAM frame fully terminates the referenced stream and
      # causes it to enter the "closed" state.  After receiving a RST_STREAM
      # on a stream, the receiver MUST NOT send additional frames for that
      # stream, except for PRIORITY.
      # https://datatracker.ietf.org/doc/html/rfc9113#section-6.4-5
      return if ctx.nil? || ctx.closed?

      fragment, data = self.class.http_response(res, @encoder)
      max_frame_size = @peer_settings[SettingsID::SETTINGS_MAX_FRAME_SIZE]
      headers = self.class.headers_binaries(stream_id, fragment, data.empty?, max_frame_size, @streams_ctx)
      datas = data.empty? ? [] : self.class.data_binaries(stream_id, data, @send_window, max_frame_size, @streams_ctx, @data_buffer)
      io.write(*headers, *datas)
    end

    def close
      @closed = true
    end

    # @return [Boolean]
    def closed?
      @closed
    end

    # @param recv_frame [Object]
    # @param streams_ctx [StreamsContext]
    # @param stream_id [Integer]
    # @param data_buffer [DataBuffer]
    # @param max_streams [Integer]
    # @param send_initial_window_size [Integer]
    # @param recv_initial_window_size [Integer]
    #
    # @return [StreamContext, StreamError, ConnectionError]
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/PerceivedComplexity
    def self.transition_stream_state_recv(recv_frame, streams_ctx, data_buffer, stream_id, max_streams, send_initial_window_size, recv_initial_window_size)
      ctx = streams_ctx[stream_id]
      return StreamError.new(ErrorCode::PROTOCOL_ERROR, stream_id, 'exceed max concurrent streams') if ctx.nil? && streams_ctx.count_active + 1 > max_streams
      return ConnectionError.new(ErrorCode::PROTOCOL_ERROR, 'even-numbered stream identifier') if ctx.nil? && stream_id.even?
      return ConnectionError.new(ErrorCode::PROTOCOL_ERROR, 'new stream identifier is less than the existing stream identifiers') if ctx.nil? && streams_ctx.last_stream_id > stream_id

      if ctx.nil?
        ctx = streams_ctx.new_context(stream_id, send_initial_window_size, recv_initial_window_size)
        # An ideal implementation would wait the RTT before removing the stream.
        streams_ctx.remove_closed(data_buffer)
      end

      obj = ctx.state_transition!(recv_frame, :recv)
      return obj if Biryani.err?(obj)

      ctx
    end
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/PerceivedComplexity

    # @param send_frame [Object]
    # @param streams_ctx [StreamsContext]
    #
    # @return [Boolean] should close connection?
    def self.transition_stream_state_send(send_frame, streams_ctx)
      stream_id = send_frame.stream_id
      typ = send_frame.f_type
      case typ
      when FrameType::SETTINGS, FrameType::PING
        false
      when FrameType::GOAWAY
        streams_ctx.close_all
        true
      else
        streams_ctx[stream_id].state_transition!(send_frame, :send) unless stream_id.zero?
        false
      end
    end

    # @param io [IO]
    # @param frame [Object]
    # @param flush [Boolean]
    def self.do_send(io, frame, flush)
      io.write(frame.to_binary_s)
      io.flush if flush
    end

    # @param stream_id [Integer]
    # @param data [String]
    # @param send_window [Window]
    # @param max_frame_size [Integer]
    # @param streams_ctx [StreamsContext]
    # @param data_buffer [DataBuffer]
    #
    # @return [Array<String>]
    def self.data_binaries(stream_id, data, send_window, max_frame_size, streams_ctx, data_buffer)
      frames, remaining = streams_ctx.sendable_datas(stream_id, data, send_window, max_frame_size)
      data_buffer.store(stream_id, remaining) unless remaining.empty?

      frames.map do |frame|
        send_window.consume!(frame.length)
        streams_ctx[stream_id].send_window.consume!(frame.length)
        transition_stream_state_send(frame, streams_ctx)
        frame.to_binary_s
      end
    end

    # @param stream_id [Integer]
    # @param fragment [String]
    # @param only_headers [Boolean]
    # @param max_frame_size [Integer]
    # @param streams_ctx [StreamsContext]
    #
    # @return [Array<String>]
    def self.headers_binaries(stream_id, fragment, only_headers, max_frame_size, streams_ctx)
      fragments = Biryani.split_bytes(fragment, max_frame_size)
      frames = fragments.each_with_index.map do |s, index|
        end_headers = index == fragments.length - 1
        if index.zero?
          Frame::Headers.new(end_headers, only_headers, stream_id, nil, nil, s, nil)
        else
          Frame::Continuation.new(end_headers, stream_id, s)
        end
      end

      frames.map do |frame|
        transition_stream_state_send(frame, streams_ctx)
        frame.to_binary_s
      end
    end

    # @param io [IO]
    #
    # @return [nil, Error]
    def self.read_http2_magic(io)
      s = io.read(CONNECTION_PREFACE_LENGTH)
      ConnectionError.new(ErrorCode::PROTOCOL_ERROR, 'invalid connection preface') if s != CONNECTION_PREFACE
    end

    # @param io [IO]
    # @param port [Ractor::Port]
    def self.recv_frames(io, port)
      loop do
        obj = Frame.read(io)
        break if obj.nil?

        port.send([:frame, obj], move: true)
      rescue Ractor::ClosedError
        # the connection has finished before the peer closes
        return linger(io)
      end

      port.send(:eof, move: true)
    rescue Ractor::ClosedError
      # the connection has finished after the peer closes
    end

    # Lingering close: discard incoming data until EOF so that close does not send RST.
    #
    # @param io [IO]
    def self.linger(io)
      Timeout.timeout(LINGER_TIMEOUT) do
        loop { io.readpartial(16_384) }
      end
    rescue *PEER_CLOSED_ERRORS, Timeout::Error
      # EOF, timeout, connection reset, etc.
    end

    # @param stream_id [Integer]
    # @param data [String]
    # @param recv_window [Window]
    # @param streams_ctx [StreamsContext]
    # @param decoder [Decoder]
    #
    # @return [Array<WindowUpdate>, ConnectionError, StreamError]
    # rubocop: disable Metrics/AbcSize
    def self.handle_data(stream_id, data, recv_window, streams_ctx, decoder)
      ctx = streams_ctx[stream_id]
      return ConnectionError.new(ErrorCode::FLOW_CONTROL_ERROR, 'DATA Frame length exceeds flow-control window size') \
        if recv_window.consume!(data.bytesize).negative? || ctx.recv_window.consume!(data.bytesize).negative?

      ctx.content << data
      if ctx.half_closed_remote?
        obj = http_request(stream_id, ctx.fragment, ctx.content, decoder)
        return obj if Biryani.err?(obj)

        ctx << obj
      end

      window_updates = []
      window_updates << Frame::WindowUpdate.new(0, recv_window.capacity - recv_window.length) if recv_window.length < recv_window.capacity / 2
      window_updates << Frame::WindowUpdate.new(stream_id, ctx.recv_window.capacity - ctx.recv_window.length) if ctx.recv_window.length < ctx.recv_window.capacity / 2
      window_updates
    end
    # rubocop: enable Metrics/AbcSize

    # @param headers [Headers]
    # @param ctx [StreamContext]
    # @param decoder [Decoder]
    #
    # @return [nil, ConnectionError, StreamError]
    def self.handle_headers(headers, ctx, decoder)
      ctx.fragment << headers.fragment
      if ctx.half_closed_remote?
        obj = http_request(headers.stream_id, ctx.fragment, ctx.content, decoder)
        return obj if Biryani.err?(obj)

        ctx << obj
      end

      nil
    end

    # @param _rst_stream [RstStream]
    # @param ctx [StreamContext]
    def self.handle_rst_stream(_rst_stream, ctx)
      ctx.close
    end

    # @param recv_settings [Settings]
    # @param peer_settings [Hash<Integer, Integer>]
    # @param encoder [Encoder]
    # @param streams_ctx [StreamsContext]
    #
    # @return [Settings]
    def self.handle_settings(recv_settings, peer_settings, encoder, streams_ctx)
      return nil if recv_settings.ack?

      peer_settings.merge!(recv_settings.setting)
      if recv_settings.setting.key?(SettingsID::SETTINGS_HEADER_TABLE_SIZE)
        max_size_limit = [recv_settings.setting[SettingsID::SETTINGS_HEADER_TABLE_SIZE], DEFAULT_HEADER_TABLE_SIZE].min
        peer_settings[SettingsID::SETTINGS_HEADER_TABLE_SIZE] = max_size_limit
        encoder.max_size_limit!(max_size_limit)
      end
      send_initial_window_size = peer_settings[SettingsID::SETTINGS_INITIAL_WINDOW_SIZE]
      streams_ctx.each do |ctx|
        ctx.send_window.update!(send_initial_window_size)
      end

      Frame::Settings.new(true, 0, {})
    end

    # @param ping [Ping]
    #
    # @return [Ping, nil]
    def self.handle_ping(ping)
      Frame::Ping.new(true, 0, ping.opaque) unless ping.ack?
    end

    # @param _goaway [Goaway]
    def self.handle_goaway(_goaway); end

    # @param window_update [WindowUpdate]
    # @param send_window [Window]
    #
    # @return [nil, ConnectionError]
    def self.handle_connection_window_update(window_update, send_window)
      send_window.increase!(window_update.window_size_increment)
      return ConnectionError.new(ErrorCode::FLOW_CONTROL_ERROR, 'flow-control window exceeds 2^31-1') if send_window.length > 2**31 - 1

      nil
    end

    # @param window_update [WindowUpdate]
    # @param streams_ctx [StreamsContext]
    #
    # @return [nil, StreamError]
    def self.handle_stream_window_update(window_update, streams_ctx)
      stream_id = window_update.stream_id
      streams_ctx[stream_id].send_window.increase!(window_update.window_size_increment)
      return StreamError.new(ErrorCode::FLOW_CONTROL_ERROR, stream_id, 'flow-control window exceeds 2^31-1') if streams_ctx[stream_id].send_window.length > 2**31 - 1

      nil
    end

    # @param stream_id [Integer]
    # @param fragment [String]
    # @param content [String]
    # @param decoder [Decoder]
    #
    # @return [HTTP::Request, ConnectionError, StreamError]
    def self.http_request(stream_id, fragment, content, decoder)
      fields = decoder.decode(fragment)
      builder = HTTP::RequestBuilder.new
      builder.fields(fields)
      builder.build(content)
    rescue HPACK::Error::Error => e
      # https://datatracker.ietf.org/doc/html/rfc9113#section-4.3-3
      ConnectionError.new(ErrorCode::COMPRESSION_ERROR, e.message)
    rescue HTTP::Error::MalformedRequestError => e
      # https://datatracker.ietf.org/doc/html/rfc9113#section-8.1.1-3
      StreamError.new(ErrorCode::PROTOCOL_ERROR, stream_id, e.message)
    end

    # @param res [HTTP::Response]
    # @param encoder [Encoder]
    #
    # @return [String] fragment
    # @return [String] data
    def self.http_response(res, encoder)
      HTTP::ResponseParser.new(res).parse(encoder)
    end

    # @return [Hash<Integer, Integer>]
    def self.default_settings
      # https://datatracker.ietf.org/doc/html/rfc9113#section-6.5.2
      {
        SettingsID::SETTINGS_HEADER_TABLE_SIZE => DEFAULT_HEADER_TABLE_SIZE,
        SettingsID::SETTINGS_ENABLE_PUSH => 1,
        SettingsID::SETTINGS_MAX_CONCURRENT_STREAMS => 0xffffffff,
        SettingsID::SETTINGS_INITIAL_WINDOW_SIZE => 65_535,
        SettingsID::SETTINGS_MAX_FRAME_SIZE => 16_384,
        SettingsID::SETTINGS_MAX_HEADER_LIST_SIZE => 0xffffffff
      }
    end
  end
  # rubocop: enable Metrics/ClassLength
end
