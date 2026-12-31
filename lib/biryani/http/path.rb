# frozen_string_literal: true

module Biryani
  module HTTP
    module Path
      ORIGIN_FORM = %r{\A/[^\x00-\x20\x7f#]*\z}n
      ASTERISK_FORM = '*'

      private_constant :ORIGIN_FORM, :ASTERISK_FORM
      Ractor.make_shareable(ORIGIN_FORM)

      # @param s [String]
      # @param method [String]
      #
      # @return [String] path
      # @return [String, nil] query
      #
      # @raise [Error::MalformedRequestError]
      def self.parse(s, method)
        validate(s, method)

        path, query = s.split('?', 2)
        [path, query]
      end

      # @param s [String]
      # @param method [String]
      #
      # @raise [Error::MalformedRequestError]
      def self.validate(s, method)
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.3.1-2.4.1
        return if ORIGIN_FORM.match?(s)
        return if s == ASTERISK_FORM && method == 'OPTIONS'

        raise Error::MalformedRequestError, 'invalid `:path` field'
      end
    end
  end
end
