require_relative '../spec_helper'

RSpec.describe HTTP::Authority do
  context 'validate' do
    it 'should validate' do
      ['example.com', 'localhost:8888', '127.0.0.1:80', '[::1]:443', 'example.com:', 'a_b.com', 'a%40b'].each do |s|
        expect { HTTP::Authority.validate(s, 'http') }.not_to raise_error
      end
    end

    it 'should not validate' do
      ['', 'a.com/x', 'a.com?x', 'a.com#x', 'a b', 'a\\b', 'a.com:x', ':80', '::1', 'a%4', "a.com\r\n", "a\xFF", "a\xFF".b].each do |s|
        expect { HTTP::Authority.validate(s, 'http') }.to raise_error HTTP::Error::MalformedRequestError
        expect { HTTP::Authority.validate(s, 'coap') }.to raise_error HTTP::Error::MalformedRequestError
      end
    end

    it 'should not validate userinfo with http or https' do
      ['user@example.com', 'user:password@example.com', '@example.com'].each do |s|
        expect { HTTP::Authority.validate(s, 'http') }.to raise_error HTTP::Error::MalformedRequestError
        expect { HTTP::Authority.validate(s, 'HTTPS') }.to raise_error HTTP::Error::MalformedRequestError
        expect { HTTP::Authority.validate(s, 'coap') }.not_to raise_error
      end
    end
  end
end
