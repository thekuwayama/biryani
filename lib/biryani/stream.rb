require_relative 'stream/pool'
require_relative 'stream/spawner'

module Biryani
  module Stream
    # @param req [HTTP::Request]
    # @param stream_id [Integer]
    # @param tx [Ractor::Port]
    # @param proc [Proc]
    def self.handle(req, stream_id, tx, proc)
      res = HTTP::Response.default
      begin
        proc.call(req, res)
        res.validate
      rescue Exception => e # rubocop: disable Lint/RescueException
        puts e.full_message(highlight: false)
        res = HTTP::Response.internal_server_error
      end

      begin
        tx.send([:response, res, stream_id], move: true)
      rescue Ractor::ClosedError
        # the Connection has already finished, so discard the response
      end
    end
  end
end
