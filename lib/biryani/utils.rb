module Biryani
  # @param obj [Object]
  #
  # @return [Boolean]
  def self.err?(obj)
    obj.is_a?(StreamError) || obj.is_a?(ConnectionError)
  end

  # @param obj [Object, ConnectionError, StreamError] frame or error
  # @param last_stream_id [Integer]
  #
  # @return [Frame]
  def self.unwrap(obj, last_stream_id)
    case obj
    when ConnectionError
      obj.goaway(last_stream_id)
    when StreamError
      obj.rst_stream
    else
      obj
    end
  end

  # Errors raised when the peer has already closed the connection (EOF, EPIPE, ECONNRESET, etc.)
  PEER_CLOSED_ERRORS = Ractor.make_shareable([IOError, SystemCallError])

  def self.ignore_peer_closed
    yield
  rescue *PEER_CLOSED_ERRORS
    nil
  end

  # Disables Nagle's algorithm, so that DATA is not held back until the peer ACKs HEADERS.
  #
  # @param io [IO]
  def self.tcp_nodelay(io)
    io.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1) if io.is_a?(TCPSocket)
  rescue SystemCallError
    # the connection still works without TCP_NODELAY, only slower
    nil
  end

  # @param obj [Object]
  #
  # @return [Boolean]
  def self.nil_or_positive?(obj)
    obj.nil? || (obj.is_a?(Integer) && obj.positive?)
  end

  # @param s [String]
  # @param max_length [Integer]
  #
  # @return [Array<String>]
  def self.split_bytes(s, max_length)
    return [] if s.empty?
    return [s] if s.bytesize <= max_length

    (0...s.bytesize).step(max_length).map { |i| s.byteslice(i, max_length) }
  end
end
