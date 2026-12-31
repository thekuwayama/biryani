# frozen_string_literal: true

module Biryani
  module HTTP
    class Request
      attr_accessor :method, :fields, :content
      attr_reader :scheme, :authority, :path, :query

      # @param method [String]
      # @param scheme [String]
      # @param authority [String]
      # @param path [String]
      # @param query [String, nil]
      # @param fields [Hash<String, Array<String>>]
      # @param content [String]
      def initialize(method, scheme, authority, path, query, fields, content)
        @method = method
        @scheme = scheme
        @authority = authority
        @path = path
        @query = query
        @fields = fields
        @content = content
      end

      # @return [Array<String>, nil]
      def trailers
        # https://datatracker.ietf.org/doc/html/rfc9110#section-6.6.2-4
        keys = (@fields['trailer'] || []).flat_map { |x| x.split(',').map(&:strip) }
        @fields.slice(*keys)
      end
    end

    class RequestBuilder
      FIELD_NAME = /\A:?[\x21-\x39\x3b-\x40\x5b-\x7e]+\z/n
      CONNECTION_SPECIFIC_FIELDS = %w[connection proxy-connection keep-alive transfer-encoding upgrade].freeze

      private_constant :FIELD_NAME, :CONNECTION_SPECIFIC_FIELDS
      Ractor.make_shareable(CONNECTION_SPECIFIC_FIELDS)

      def initialize
        @pseudo_fields = PseudoFields.new
        @fields = {} # Hash<String, Array<String>>
      end

      # @param name [String]
      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def field(name, value)
        # `Ractor.send(req, move: true)` moves entries in HPACK::DynamicTable; therefore, a `dup` call is required.
        value = value.dup
        self.class.validate_field(name, value)

        if name.start_with?(':')
          raise Error::MalformedRequestError, 'appear pseudo-header fields after regular fields' unless @fields.empty?

          pseudo_field(name, value)
        else
          (@fields[name] ||= []) << value
        end
      end

      # @param arr [Array]
      #
      # @raise [Error::MalformedRequestError]
      def fields(arr)
        arr.each do |name, value|
          field(name, value)
        end
      end

      # @param s [String]
      #
      # @return [Request]
      #
      # @raise [Error::MalformedRequestError]
      def build(s)
        self.class.build(@pseudo_fields, @fields, s)
      end

      # @param name [String]
      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      # rubocop: disable Metrics/CyclomaticComplexity
      def self.validate_field(name, value)
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.2.1
        raise Error::MalformedRequestError, 'invalid field name' unless name.match?(FIELD_NAME)
        raise Error::MalformedRequestError, 'field value contains NUL, LF or CR' if value.count("\0\r\n").positive?
        raise Error::MalformedRequestError, 'field value starts/ends with SP or HTAB' if value.start_with?(' ', "\t") || value.end_with?(' ', "\t")
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.2.2
        raise Error::MalformedRequestError, 'connection-specific field is forbidden' if CONNECTION_SPECIFIC_FIELDS.include?(name)
        raise Error::MalformedRequestError, '`TE` field has a value other than `trailers`' if name == 'te' && value != 'trailers'
      end
      # rubocop: enable Metrics/CyclomaticComplexity

      # @param pseudo_fields [PseudoFields]
      # @param fields [Hash<String, Array<String>>]
      # @param s [String]
      #
      # @return [Request]
      #
      # @raise [Error::MalformedRequestError]
      def self.build(pseudo_fields, fields, s)
        raise Error::MalformedRequestError, 'missing pseudo-header fields' if pseudo_fields.missing?
        raise Error::MalformedRequestError, 'invalid content-length' if fields.key?('content-length') && !s.empty? && s.length != fields['content-length'][0].to_i

        scheme = pseudo_fields.scheme
        Scheme.validate(scheme)
        authority = authority(pseudo_fields, fields)
        Authority.validate(authority, scheme)
        method = pseudo_fields.method.upcase
        path, query = Path.parse(pseudo_fields.path, method)
        fields['cookie'] = [fields['cookie'].join('; ')] if fields.key?('cookie')
        Request.new(method, scheme, authority, path, query, fields, s)
      end

      # @param pseudo_fields [PseudoFields]
      # @param fields [Hash<String, Array<String>>]
      #
      # @return [String]
      #
      # @raise [Error::MalformedRequestError]
      # rubocop: disable Metrics/CyclomaticComplexity
      # rubocop: disable Metrics/PerceivedComplexity
      def self.authority(pseudo_fields, fields)
        host = fields['host']
        # https://datatracker.ietf.org/doc/html/rfc9110#section-5.3-3
        raise Error::MalformedRequestError, 'duplicated host fields' if !host.nil? && host.length > 1

        authority = pseudo_fields.authority
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.3.1-2.3.3
        raise Error::MalformedRequestError, 'mismatched :authority and host fields' if !authority.nil? && !host.nil? && authority.downcase != host[0].downcase

        s = authority || host&.first
        # https://datatracker.ietf.org/doc/html/rfc9110#section-4.2.1-4
        # https://datatracker.ietf.org/doc/html/rfc9110#section-4.2.2-4
        raise Error::MalformedRequestError, 'missing :authority and host fields' if s.nil? || s.empty?

        s
      end
      # rubocop: enable Metrics/CyclomaticComplexity
      # rubocop: enable Metrics/PerceivedComplexity

      private

      # @param name [String]
      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def pseudo_field(name, value)
        case name
        when ':method'
          @pseudo_fields.method = value
        when ':scheme'
          @pseudo_fields.scheme = value
        when ':authority'
          @pseudo_fields.authority = value
        when ':path'
          @pseudo_fields.path = value
        else
          raise Error::MalformedRequestError, 'unknown pseudo-header field name'
        end
      end
    end
  end
end
