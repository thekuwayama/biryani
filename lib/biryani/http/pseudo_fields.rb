# frozen_string_literal: true

module Biryani
  module HTTP
    class PseudoFields
      attr_reader :method, :scheme, :authority, :path

      def initialize
        @method = nil # String, nil
        @scheme = nil # String, nil
        @authority = nil # String, nil
        @path = nil # String, nil
      end

      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def method=(value)
        validate(':method', @method, value)
        @method = value
      end

      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def scheme=(value)
        validate(':scheme', @scheme, value)
        @scheme = value
      end

      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def authority=(value)
        validate(':authority', @authority, value)
        @authority = value
      end

      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def path=(value)
        validate(':path', @path, value)
        @path = value
      end

      # @return [Boolean]
      def missing?
        # https://datatracker.ietf.org/doc/html/rfc9113#section-8.3.1-3
        @method.nil? || @scheme.nil? || @path.nil?
      end

      private

      # @param name [String]
      # @param current [String, nil]
      # @param value [String]
      #
      # @raise [Error::MalformedRequestError]
      def validate(name, current, value)
        raise Error::MalformedRequestError, 'duplicated pseudo-header fields' unless current.nil?
        raise Error::MalformedRequestError, "invalid `#{name}` field" if value.empty?
      end
    end
  end
end
