module Biryani
  class Connection
    class Spawner
      # @param spawner [Stream::Spawner, Stream::Pool]
      def initialize(spawner)
        @spawner = spawner
      end

      # @param socket [Socket]
      def accept(socket)
        io = socket.accept
        r = Ractor.new(@spawner) do |spawner_|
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
  end
end
