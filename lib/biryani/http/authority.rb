# frozen_string_literal: true

module Biryani
  module HTTP
    module Authority
      # https://datatracker.ietf.org/doc/html/rfc3986#section-3.2
      USERINFO = /(?:[A-Za-z0-9\-._~!$&'()*+,;=:]|%\h\h)*@/
      HOST_PORT = /(?:\[[A-Za-z0-9\-._~!$&'()*+,;=:]+\]|(?:[A-Za-z0-9\-._~!$&'()*+,;=]|%\h\h)+)(?::\d*)?/
      WITHOUT_USERINFO = /\A#{HOST_PORT}\z/
      WITH_USERINFO = /\A(?:#{USERINFO})?#{HOST_PORT}\z/

      private_constant :USERINFO, :HOST_PORT, :WITHOUT_USERINFO, :WITH_USERINFO
      Ractor.make_shareable(WITHOUT_USERINFO)
      Ractor.make_shareable(WITH_USERINFO)

      # @param s [String]
      # @param scheme [String]
      #
      # @raise [Error::MalformedRequestError]
      def self.validate(s, scheme)
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.3.1-2.3.8
        pattern = %w[http https].include?(scheme.downcase) ? WITHOUT_USERINFO : WITH_USERINFO
        raise Error::MalformedRequestError, 'invalid :authority or host field' unless pattern.match?(s.b)
      end
    end
  end
end
