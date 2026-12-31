module Biryani
  # rubocop: disable Metrics/ClassLength
  class State
    def initialize
      @state = :idle
    end

    # @param frame [Object]
    # @param direction [:send, :recv]
    def transition!(frame, direction)
      obj = self.class.next(@state, frame, direction)
      return obj if Biryani.err?(obj)

      @state = obj
    end

    #                          +--------+
    #                  send PP |        | recv PP
    #                 ,--------+  idle  +--------.
    #                /         |        |         \
    #               v          +--------+          v
    #        +----------+          |           +----------+
    #        |          |          | send H /  |          |
    # ,------+ reserved |          | recv H    | reserved +------.
    # |      | (local)  |          |           | (remote) |      |
    # |      +---+------+          v           +------+---+      |
    # |          |             +--------+             |          |
    # |          |     recv ES |        | send ES     |          |
    # |   send H |     ,-------+  open  +-------.     | recv H   |
    # |          |    /        |        |        \    |          |
    # |          v   v         +---+----+         v   v          |
    # |      +----------+          |           +----------+      |
    # |      |   half-  |          |           |   half-  |      |
    # |      |  closed  |          | send R /  |  closed  |      |
    # |      | (remote) |          | recv R    | (local)  |      |
    # |      +----+-----+          |           +-----+----+      |
    # |           |                |                 |           |
    # |           | send ES /      |       recv ES / |           |
    # |           |  send R /      v        send R / |           |
    # |           |  recv R    +--------+   recv R   |           |
    # | send R /  `----------->|        |<-----------'  send R / |
    # | recv R                 | closed |               recv R   |
    # `----------------------->|        |<-----------------------'
    #                          +--------+
    # https://datatracker.ietf.org/doc/html/rfc9113#section-5.1
    #
    # @param state [Symbol]
    # @param frame [Object]
    # @param direction [:send, :recv]
    #
    # @raise [StandardError]
    #
    # @return [Symbol, ConnectionError]
    def self.next(state, frame, direction)
      direction == :send ? next_send(state, frame) : next_recv(state, frame)
    end

    # @param state [Symbol]
    # @param frame [Object]
    #
    # @raise [StandardError]
    #
    # @return [Symbol]
    # rubocop: disable Metrics/AbcSize
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/MethodLength
    # rubocop: disable Metrics/PerceivedComplexity
    def self.next_send(state, frame)
      typ = frame.f_type
      case state
      when :idle
        case typ
        in FrameType::PUSH_PROMISE
          :reserved_local
        else
          unreachable(state, typ, :send)
        end
      when :receiving_continuation_and_data
        case typ
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :receiving_continuation
        case typ
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :receiving_data
        case typ
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :receiving_trailer_continuation
        case typ
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :reserved_remote, :reserved_local
        # TODO
        state
      when :half_closed_remote
        case typ
        in FrameType::HEADERS if frame.end_headers? && !frame.end_stream?
          :sending_data
        in FrameType::HEADERS if frame.end_headers?
          :closed
        in FrameType::HEADERS if frame.end_stream?
          :sending_continuation
        in FrameType::HEADERS
          :sending_continuation_and_data
        in FrameType::RST_STREAM
          :closed
        in FrameType::WINDOW_UPDATE
          state
        else
          unreachable(state, typ, :send)
        end
      when :sending_continuation_and_data
        case typ
        in FrameType::CONTINUATION if frame.end_headers?
          :sending_data
        in FrameType::CONTINUATION
          state
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :sending_continuation
        case typ
        in FrameType::CONTINUATION if frame.end_headers?
          :closed
        in FrameType::CONTINUATION
          state
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      when :sending_data
        case typ
        in FrameType::DATA if frame.end_stream?
          :closed
        in FrameType::DATA
          state
        in FrameType::RST_STREAM
          :closed
        else
          unreachable(state, typ, :send)
        end
      else
        unreachable(state, typ, :send)
      end
    end
    # rubocop: enable Metrics/AbcSize
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/MethodLength
    # rubocop: enable Metrics/PerceivedComplexity

    # @param state [Symbol]
    # @param frame [Object]
    #
    # @return [Symbol, ConnectionError]
    # rubocop: disable Metrics/AbcSize
    # rubocop: disable Metrics/CyclomaticComplexity
    # rubocop: disable Metrics/MethodLength
    # rubocop: disable Metrics/PerceivedComplexity
    def self.next_recv(state, frame)
      typ = frame.f_type
      case state
      when :idle
        case typ
        in FrameType::HEADERS if frame.end_stream? && frame.end_headers?
          :half_closed_remote
        in FrameType::HEADERS if frame.end_headers?
          :receiving_data
        in FrameType::HEADERS if frame.end_stream?
          :receiving_continuation
        in FrameType::HEADERS
          :receiving_continuation_and_data
        in FrameType::PRIORITY
          state
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :receiving_continuation_and_data
        case typ
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::CONTINUATION if frame.end_headers?
          :receiving_data
        in FrameType::CONTINUATION
          state
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :receiving_continuation
        case typ
        in FrameType::DATA if frame.end_stream?
          :half_closed_remote
        in FrameType::DATA
          :receiving_data
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::CONTINUATION if frame.end_headers?
          :half_closed_remote
        in FrameType::CONTINUATION
          state
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :receiving_data
        case typ
        in FrameType::DATA if frame.end_stream?
          :half_closed_remote
        in FrameType::DATA
          state
        in FrameType::HEADERS if !frame.end_stream?
          unexpected(ErrorCode::PROTOCOL_ERROR, state, typ, :recv)
        in FrameType::HEADERS if frame.end_headers?
          :half_closed_remote
        in FrameType::HEADERS
          :receiving_trailer_continuation
        in FrameType::PRIORITY
          state
        in FrameType::RST_STREAM
          :closed
        in FrameType::WINDOW_UPDATE
          state
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :receiving_trailer_headers
        case typ
        in FrameType::HEADERS if !frame.end_stream?
          unexpected(ErrorCode::PROTOCOL_ERROR, state, typ, :recv)
        in FrameType::HEADERS if frame.end_headers?
          :half_closed_remote
        in FrameType::HEADERS
          :receiving_trailer_continuation
        in FrameType::WINDOW_UPDATE
          state
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :receiving_trailer_continuation
        case typ
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::CONTINUATION if frame.end_headers?
          :half_closed_remote
        in FrameType::CONTINUATION
          :receiving_trailer_continuation
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :reserved_remote, :reserved_local
        # TODO
        state
      when :half_closed_remote
        case typ
        in FrameType::PRIORITY
          state
        in FrameType::RST_STREAM
          :closed
        in FrameType::WINDOW_UPDATE
          state
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :sending_continuation_and_data
        case typ
        in FrameType::PRIORITY
          state
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :sending_continuation
        case typ
        in FrameType::PRIORITY
          state
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :sending_data
        case typ
        in FrameType::PRIORITY
          state
        in FrameType::WINDOW_UPDATE
          state
        in FrameType::RST_STREAM
          :closed
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      when :closed
        case typ
        in FrameType::PRIORITY
          state
        in FrameType::RST_STREAM
          state
        else
          unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
        end
      else
        unexpected(ErrorCode::STREAM_CLOSED, state, typ, :recv)
      end
    end
    # rubocop: enable Metrics/AbcSize
    # rubocop: enable Metrics/CyclomaticComplexity
    # rubocop: enable Metrics/MethodLength
    # rubocop: enable Metrics/PerceivedComplexity

    def self.unexpected(error_code, state, typ, direction)
      ConnectionError.new(error_code, "#{direction} unexpected #{format('0x%02x', typ)} frame in #{state}")
    end

    def self.unreachable(state, typ, direction)
      raise "#{direction} unexpected #{format('0x%02x', typ)} frame in #{state}"
    end

    def close
      @state = :closed
    end

    # @return [Boolean]
    def closed?
      @state == :closed
    end

    # @return [Boolean]
    def idle?
      @state == :idle
    end

    # @return [Boolean]
    def active?
      !%i[idle reserved_local reserved_remote closed].include?(@state)
    end

    # @return [Boolean]
    def half_closed_remote?
      @state == :half_closed_remote
    end

    # @return [Boolean]
    def receiving_continuation?
      %i[receiving_continuation receiving_continuation_and_data receiving_trailer_continuation].include?(@state)
    end
  end
  # rubocop: enable Metrics/ClassLength
end
