module Biryani
  class Server
    # @param proc [Proc]
    # @param stream_workers [Integer, nil]
    # @param max_connections [Integer, nil]
    def initialize(proc, stream_workers: nil, max_connections: nil)
      raise ArgumentError, 'stream_workers is neither nil nor a positive Integer' unless Biryani.nil_or_positive?(stream_workers)
      raise ArgumentError, 'max_connections is neither nil nor a positive Integer' unless Biryani.nil_or_positive?(max_connections)

      @proc = proc
      @stream_workers = stream_workers
      @max_connections = max_connections
    end

    # @param socket [Socket]
    def run(socket)
      streams = Ractor.make_shareable(@stream_workers.nil? ? Stream::Spawner.new(@proc) : Stream::Pool.new(@proc, @stream_workers))
      connections = @max_connections.nil? ? Connection::Spawner.new(streams) : Connection::Pool.new(streams, @max_connections)

      loop do
        connections.accept(socket)
      end
    end
  end
end
