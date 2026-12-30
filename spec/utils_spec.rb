require_relative 'spec_helper'

RSpec.describe Biryani do
  let(:data) do
    Frame::Data.new(false, 2, 'Hello, world!', 'Howdy!')
  end
  let(:connection_error) do
    ConnectionError.new(ErrorCode::NO_ERROR, 'debug')
  end
  let(:stream_error) do
    StreamError.new(ErrorCode::NO_ERROR, 1, 'debug')
  end

  context 'err?' do
    it 'should be not error' do
      expect(Biryani.err?(data)).to eq false
    end

    it 'should be error' do
      expect(Biryani.err?(connection_error)).to eq true
    end

    it 'should be error' do
      expect(Biryani.err?(stream_error)).to eq true
    end
  end

  context 'unwrap' do
    it 'should unwrap' do
      expect(Biryani.unwrap(data, 0x01)).to eq data
    end

    it 'should unwrap' do
      expect(Biryani.unwrap(connection_error, 0x01)).to be_kind_of Frame::Goaway
    end

    it 'should unwrap' do
      expect(Biryani.unwrap(stream_error, 0x01)).to be_kind_of Frame::RstStream
    end
  end

  context 'ignore_peer_closed' do
    it 'should ignore errors raised because the peer has closed the connection' do
      expect { Biryani.ignore_peer_closed { raise Errno::EPIPE } }.not_to raise_error
      expect { Biryani.ignore_peer_closed { raise Errno::ECONNRESET } }.not_to raise_error
      expect { Biryani.ignore_peer_closed { raise IOError } }.not_to raise_error
    end

    it 'should not ignore other errors' do
      expect { Biryani.ignore_peer_closed { raise StandardError } }.to raise_error StandardError
    end
  end

  context 'tcp_nodelay' do
    context 'with TCPSocket' do
      let!(:server) { TCPServer.new('127.0.0.1', 0) }
      let!(:client) { TCPSocket.new('127.0.0.1', server.addr[1]) }

      after { [client, server].each(&:close) }

      it 'should enable TCP_NODELAY' do
        client.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 0)

        Biryani.tcp_nodelay(client)
        expect(client.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY).bool).to eq true
      end

      it 'should ignore errors raised by setsockopt' do
        allow(client).to receive(:setsockopt).and_raise(Errno::EINVAL)
        expect { Biryani.tcp_nodelay(client) }.not_to raise_error
      end
    end

    context 'with UNIXSocket' do
      let(:ios) { UNIXSocket.pair }

      after { ios.each(&:close) }

      it 'should not raise error' do
        expect { Biryani.tcp_nodelay(ios.first) }.not_to raise_error
      end
    end
  end
end
