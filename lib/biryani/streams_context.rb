module Biryani
  class StreamsContext
    attr_accessor :tx
    attr_reader :count_active, :receiving_continuation_stream_id, :closed_stream_ids, :last_stream_id

    # @param spawner [Stream::Spawner, Stream::Pool]
    # @param tx [Ractor::Port]
    def initialize(spawner, tx)
      @h = {} # Hash<Integer, StreamContext>
      @spawner = spawner
      @tx = tx
      @count_active = 0
      @receiving_continuation_stream_id = nil # Integer, nil
      @closed_stream_ids = [] # Array<Integer>
      @last_stream_id = 0
    end

    # @param stream_id [Integer]
    # @param send_initial_window_size [Integer]
    # @param recv_initial_window_size [Integer]
    #
    # @return [StreamContext]
    def new_context(stream_id, send_initial_window_size, recv_initial_window_size)
      ctx = StreamContext.new(stream_id, send_initial_window_size, recv_initial_window_size, @spawner, @tx, self)
      @h[stream_id] = ctx
      ctx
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

    # @return [Boolean]
    def none_half_closed_remote?
      @h.each_value.none?(&:half_closed_remote?)
    end

    # @param ctx [StreamContext]
    # @param was_active [Boolean]
    # @param was_closed [Boolean]
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/PerceivedComplexity
    def state_changed(ctx, was_active, was_closed)
      stream_id = ctx.stream_id
      active = ctx.active?
      @last_stream_id = stream_id if stream_id > @last_stream_id && !ctx.idle?
      @closed_stream_ids << stream_id if ctx.closed? && !was_closed
      @count_active += active ? 1 : -1 if active != was_active

      if ctx.receiving_continuation?
        @receiving_continuation_stream_id = stream_id
      elsif @receiving_continuation_stream_id == stream_id
        @receiving_continuation_stream_id = nil
      end
    end
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/PerceivedComplexity

    # @param stream_id [Integer]
    # @param data [String]
    # @param send_window [Window]
    # @param max_frame_size [Integer]
    #
    # @return [Array<Object>] frames
    # @return [String]
    def sendable_datas(stream_id, data, send_window, max_frame_size)
      len = [data.bytesize, send_window.length, @h[stream_id].send_window.length].min.clamp(0..)

      payload = data[0...len]
      remaining = data[len..] || ''

      payloads = Biryani.split_bytes(payload, max_frame_size)
      frames = payloads.each_with_index.map do |s, index|
        end_stream = remaining.empty? && index == payloads.length - 1
        Frame::Data.new(end_stream, stream_id, s, nil)
      end

      [frames, remaining]
    end

    # @param data_buffer [DataBuffer]
    def remove_closed(data_buffer)
      @closed_stream_ids, removable_ids = @closed_stream_ids.partition { |id| data_buffer.has?(id) }
      removable_ids.each do |id|
        @h.delete(id)
      end
    end

    def close_all
      each(&:close)
    end
  end

  class StreamContext
    attr_accessor :send_window, :recv_window, :fragment, :content
    attr_reader :stream_id

    # @param stream_id [Integer]
    # @param send_initial_window_size [Integer]
    # @param recv_initial_window_size [Integer]
    # @param spawner [Stream::Spawner, Stream::Pool]
    # @param tx [Ractor::Port]
    # @param streams_ctx [StreamsContext, nil]
    def initialize(stream_id, send_initial_window_size, recv_initial_window_size, spawner, tx, streams_ctx = nil)
      @stream_id = stream_id
      @spawner = spawner
      @tx = tx
      @streams_ctx = streams_ctx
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
      was_active = active?
      was_closed = closed?
      @state.close
      @streams_ctx&.state_changed(self, was_active, was_closed)
    end

    # @param frame [Object]
    # @param direction [:send, :recv]
    def state_transition!(frame, direction)
      was_active = active?
      was_closed = closed?
      obj = @state.transition!(frame, direction)
      @streams_ctx&.state_changed(self, was_active, was_closed)
      obj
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
