module Biryani
  class Server
    # @param proc [Proc]
    # @param stream_workers [Integer, nil]
    # @param max_connections [Integer, nil]
    def initialize(proc, stream_workers: nil, max_connections: nil)
      raise ArgumentError, 'stream_workers is neither nil nor a positive Integer' unless nil_or_positive?(stream_workers)
      raise ArgumentError, 'max_connections is neither nil nor a positive Integer' unless nil_or_positive?(max_connections)

      @proc = proc
      @stream_workers = stream_workers
      @max_connections = max_connections
    end

    # @param socket [Socket]
    def run(socket)
      spawner = Ractor.make_shareable(pool? ? Stream::Pool.new(@proc, @stream_workers) : Stream::Spawner.new(@proc))
      finished = Ractor::Port.new unless @max_connections.nil?
      connections = 0

      loop do
        if connections == @max_connections
          finished.receive
          connections -= 1
        end

        serve(socket.accept, spawner, finished)
        connections += 1
      end
    end

    private

    # @param io [IO]
    # @param spawner [Stream::Spawner, Stream::Pool]
    # @param finished [Ractor::Port, nil]
    def serve(io, spawner, finished)
      r = Ractor.new(spawner, finished) do |spawner_, finished_|
        io_ = Ractor.recv
        Biryani.tcp_nodelay(io_)
        conn = Connection.new(spawner_)
        conn.serve(io_)
      ensure
        Biryani.ignore_peer_closed { io_&.close }
        finished_&.send(nil)
      end
      r.send(io, move: true)
    end

    # @return [Boolean]
    def pool?
      !@stream_workers.nil?
    end

    # @param value [Object]
    #
    # @return [Boolean]
    def nil_or_positive?(value)
      value.nil? || (value.is_a?(::Integer) && value.positive?)
    end
  end
end
