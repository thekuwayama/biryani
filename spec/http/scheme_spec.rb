require_relative '../spec_helper'

RSpec.describe HTTP::Scheme do
  context 'validate' do
    it 'should validate' do
      ['http', 'https', 'HTTPS', 'coap+tcp'].each do |s|
        expect { HTTP::Scheme.validate(s) }.not_to raise_error
      end
    end

    it 'should not validate' do
      ['', '1http', 'ht tp', 'http:', 'http://example.com/', "http\n", "ht\xFFtp", "ht\xFFtp".b].each do |s|
        expect { HTTP::Scheme.validate(s) }.to raise_error HTTP::Error::MalformedRequestError
      end
    end
  end
end
