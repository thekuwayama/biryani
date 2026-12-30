module Biryani
  module Stream
    class Pool
      # @param proc [Proc]
      # @param worker_count [Integer]
      def initialize(proc, worker_count)
        @workers = Array.new(worker_count) { Pool.spawn_worker(proc) }
      end

      # @param req [HTTP::Request]
      # @param stream_id [Integer]
      # @param tx [Ractor::Port]
      def execute(req, stream_id, tx)
        @workers.sample.send([req, stream_id, tx], move: true)
      end

      # @param proc [Proc]
      #
      # @return [Ractor]
      def self.spawn_worker(proc)
        Ractor.new(proc) do |proc_|
          loop do
            req, stream_id, tx = Ractor.recv
            Stream.handle(req, stream_id, tx, proc_)
          end
        end
      end
    end
  end
end
