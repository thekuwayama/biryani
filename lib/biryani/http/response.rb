# frozen_string_literal: true

module Biryani
  module HTTP
    class Response
      FORBIDDEN_KEY_CHARS = (0x00..0x20).chain([0x3a]).chain(0x41..0x5a).chain(0x7f..0xff).to_a.freeze
      FORBIDDEN_VALUE_CHARS = [0x00, 0x0a, 0x0d].freeze

      attr_accessor :status, :fields, :content

      # @param status [Integer]
      # @param fields [Hash<String, Array<String>>]
      # @param content [String, nil]
      def initialize(status, fields, content)
        @status = status
        @fields = fields
        @content = content
      end

      # @raise [InvalidResponseError]
      def validate
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.2.1
        raise Error::InvalidResponseError, 'invalid HTTP status' if @status < 100 || @status >= 600
        raise Error::InvalidResponseError, 'HTTP field name contains invalid characters' if (@fields.keys.join.downcase.bytes.uniq & FORBIDDEN_KEY_CHARS).any?
        raise Error::InvalidResponseError, 'HTTP content is not a String' unless @content.nil? || @content.is_a?(String)

        @fields.each_value { |values| self.class.validate_field_values(values) }
      end

      # @param values [Array<String>]
      #
      # @raise [InvalidResponseError]
      def self.validate_field_values(values)
        raise Error::InvalidResponseError, 'HTTP field value is not an Array of String' unless values.is_a?(Array) && values.all?(String)
        raise Error::InvalidResponseError, 'HTTP field value contains NUL, LF or CR' if (values.join.bytes.uniq & FORBIDDEN_VALUE_CHARS).any?
        raise Error::InvalidResponseError, 'HTTP field value starts/ends with SP or HTAB' if values.any? { |s| s.start_with?("\t", ' ') || s.end_with?("\t", ' ') }
      end

      def self.default
        Response.new(0, {}, nil)
      end

      def self.internal_server_error
        Response.new(500, {}, 'Internal Server Error')
      end
    end

    class ResponseParser
      # @param res [Response]
      def initialize(res)
        @res = res
      end

      # @return [Array]
      def fields
        fields = [[':status', @res.status.to_s]]
        @res.fields.each do |name, values|
          values.each { |value| fields << [name.to_s.downcase, value.b] }
        end

        fields
      end

      # @return [String]
      def content
        @res.content.to_s.b
      end

      # @param encoder [Encoder]
      #
      # @return [String] fragment
      # @return [String] data
      def parse(encoder)
        [encoder.encode(fields), content]
      end
    end
  end
end
