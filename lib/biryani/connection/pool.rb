module Biryani
  class Connection
    class Pool
      # @param spawner [Stream::Spawner, Stream::Pool]
      # @param max_connections [Integer]
      def initialize(spawner, max_connections)
        @idle = Ractor::Port.new
        max_connections.times { Pool.spawn_worker(spawner, @idle) }
      end

      # @param socket [Socket]
      def accept(socket)
        worker = @idle.receive
        worker.send(socket.accept, move: true)
      end

      # @param spawner [Stream::Spawner, Stream::Pool]
      # @param idle [Ractor::Port]
      #
      # @return [Ractor]
      def self.spawn_worker(spawner, idle)
        Ractor.new(spawner, idle) do |spawner_, idle_|
          loop do
            idle_.send(Ractor.current)
            io = Ractor.recv
            Biryani.tcp_nodelay(io)
            Connection.new(spawner_).serve(io)
          ensure
            Biryani.ignore_peer_closed { io&.close }
          end
        end
      end
    end
  end
end
