# frozen_string_literal: true

module Biryani
  module HTTP
    module Scheme
      # https://datatracker.ietf.org/doc/html/rfc3986#section-3.1
      SCHEME = /\A[A-Za-z][A-Za-z0-9+\-.]*\z/

      private_constant :SCHEME
      Ractor.make_shareable(SCHEME)

      # @param s [String]
      #
      # @raise [Error::MalformedRequestError]
      def self.validate(s)
        return if %w[http https].include?(s)

        raise Error::MalformedRequestError, 'invalid `:scheme` field' unless SCHEME.match?(s.b)
      end
    end
  end
end
