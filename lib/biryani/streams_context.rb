module Biryani
  class StreamsContext
    attr_accessor :tx

    # @param spawner [Stream::Spawner, Stream::Pool]
    # @param tx [Ractor::Port]
    def initialize(spawner, tx)
      @h = {} # Hash<Integer, StreamContext>
      @spawner = spawner
      @tx = tx
    end

    # @param stream_id [Integer]
    # @param send_initial_window_size [Integer]
    # @param recv_initial_window_size [Integer]
    #
    # @return [StreamContext]
    def new_context(stream_id, send_initial_window_size, recv_initial_window_size)
      ctx = StreamContext.new(stream_id, send_initial_window_size, recv_initial_window_size, @spawner, @tx)
      @h[stream_id] = ctx
      ctx
    end

    # @param stream_id [Integer]
    def delete(stream_id)
      @h.delete(stream_id)
    end

    # @param stream_id [Integer]
    #
    # @return [StreamContext, nil]
    def [](stream_id)
      @h[stream_id]
    end

    # @param stream_id [Integer]
    #
    # @return [Boolean]
    def closed?(stream_id)
      ctx = @h[stream_id]
      # Streams initiated by a client MUST use odd-numbered stream
      # identifiers; those initiated by the server MUST use even-numbered
      # stream identifiers.
      # https://datatracker.ietf.org/doc/html/rfc9113#section-5.1.1-1
      ctx.nil? ? stream_id.odd? && stream_id < last_stream_id : ctx.closed?
    end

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
        @h[stream_id].nil?
      when FrameType::WINDOW_UPDATE, FrameType::RST_STREAM
        # An endpoint that sends a frame with the END_STREAM flag set or a
        # RST_STREAM frame might receive a WINDOW_UPDATE or RST_STREAM frame
        # from its peer in the time before the peer receives and processes the
        # frame that closes the stream.
        # https://datatracker.ietf.org/doc/html/rfc9113#section-5.1-7.14.4
        closed?(stream_id)
      else
        false
      end
    end

    # @return [Integer]
    def length
      @h.length
    end

    # @return [Boolean]
    def empty?
      @h.empty?
    end

    def each(&block)
      @h.each_value(&block)
    end

    # @return [Integer]
    def count_active
      @h.values.filter(&:active?).length
    end

    # @return [Boolean]
    def none_half_closed_remote?
      @h.each_value.none?(&:half_closed_remote?)
    end

    # @return [Integer, nil]
    def receiving_continuation_stream_id
      @h.find { |_, ctx| ctx.receiving_continuation? }&.first
    end

    # @return [Array<Integer>]
    def closed_stream_ids
      @h.filter { |_, ctx| ctx.closed? }.keys
    end

    # @return [Integer]
    def last_stream_id
      @h.reject { |_, ctx| ctx.idle? }.keys.max || 0
    end

    # @param stream_id [Integer]
    # @param data [String]
    # @param send_window [Window]
    # @param max_frame_size [Integer]
    #
    # @return [Array<Object>] frames
    # @return [String]
    def sendable_datas(stream_id, data, send_window, max_frame_size)
      len = [data.bytesize, send_window.length, @h[stream_id].send_window.length].min

      payload = data[0...len]
      remains = data[len..] || ''

      len = (len + max_frame_size - 1) / max_frame_size
      frames = payload.gsub(/.{1,#{max_frame_size}}/m).with_index.map do |s, index|
        end_stream = remains.empty? && index == len - 1
        Frame::Data.new(end_stream, stream_id, s, nil)
      end

      [frames, remains]
    end

    # @param data_buffer [DataBuffer]
    def remove_closed(data_buffer)
      closed_ids = closed_stream_ids.filter { |id| !data_buffer.has?(id) }
      closed_ids.each do |id|
        @h.delete(id)
      end
    end

    def close_all
      each(&:close)
    end
  end

  class StreamContext
    attr_accessor :send_window, :recv_window, :fragment, :content

    # @param stream_id [Integer]
    # @param send_initial_window_size [Integer]
    # @param recv_initial_window_size [Integer]
    # @param spawner [Stream::Spawner, Stream::Pool]
    # @param tx [Ractor::Port]
    def initialize(stream_id, send_initial_window_size, recv_initial_window_size, spawner, tx)
      @stream_id = stream_id
      @spawner = spawner
      @tx = tx
      @send_window = Window.new(send_initial_window_size)
      @recv_window = Window.new(recv_initial_window_size)
      @fragment = ''.b
      @content = ''.b
      @state = State.new
    end

    # @param req [HTTP::Request]
    def <<(req)
      @spawner.execute(req, @stream_id, @tx)
    end

    def close
      @state.close
    end

    # @param frame [Object]
    # @param direction [:send, :recv]
    def state_transition!(frame, direction)
      @state.transition!(frame, direction)
    end

    # @return [Boolean]
    def closed?
      @state.closed?
    end

    # @return [Boolean]
    def idle?
      @state.idle?
    end

    # @return [Boolean]
    def active?
      @state.active?
    end

    # @return [Boolean]
    def half_closed_remote?
      @state.half_closed_remote?
    end

    # @return [Boolean]
    def receiving_continuation?
      @state.receiving_continuation?
    end
  end
end
