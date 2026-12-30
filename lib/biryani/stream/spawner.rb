module Biryani
  module Stream
    class Spawner
      # @param proc [Proc]
      def initialize(proc)
        @proc = proc
      end

      # @param req [HTTP::Request]
      # @param stream_id [Integer]
      # @param tx [Ractor::Port]
      def execute(req, stream_id, tx)
        r = Ractor.new(stream_id, tx, @proc) do |stream_id_, tx_, proc_|
          Stream.handle(Ractor.recv, stream_id_, tx_, proc_)
        end
        r.send(req, move: true)
      end
    end
  end
end
