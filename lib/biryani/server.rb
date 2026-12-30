module Biryani
  class Server
    # @param proc [Proc]
    # @param stream_workers [Integer, nil]
    def initialize(proc, stream_workers: nil)
      raise ArgumentError, 'stream_workers is neither nil nor a positive Integer' \
        unless stream_workers.nil? || (stream_workers.is_a?(::Integer) && stream_workers.positive?)

      @proc = proc
      @stream_workers = stream_workers
    end

    # @param socket [Socket]
    def run(socket)
      spawner = Ractor.make_shareable(pool? ? Stream::Pool.new(@proc, @stream_workers) : Stream::Spawner.new(@proc))

      loop do
        io = socket.accept
        r = Ractor.new(spawner) do |spawner_|
          io_ = Ractor.recv
          Biryani.tcp_nodelay(io_)
          conn = Connection.new(spawner_)
          conn.serve(io_)
        ensure
          Biryani.ignore_peer_closed { io_&.close }
        end
        r.send(io, move: true)
      end
    end

    private

    # @return [Boolean]
    def pool?
      !@stream_workers.nil?
    end
  end
end
