require_relative '../spec_helper'

RSpec.describe HTTP::Request do
  context 'trailers' do
    it 'should be empty' do
      expect(HTTP::Request.new('get', 'http', 'localhost:8888', '/', nil, {}, '').trailers.empty?).to eq true
    end

    let(:req) do
      HTTP::Request.new('GET', 'http', 'localhost:8888', '/', nil, { 'trailer' => %w[a b], 'a' => ['1'], 'b' => ['2'], 'c' => ['3'] }, '')
    end
    it 'should return' do
      expect(req.trailers['a']).to eq ['1']
      expect(req.trailers['b']).to eq ['2']
      expect(req.trailers['c']).to eq nil
    end
  end
end

RSpec.describe HTTP::RequestBuilder do
  context 'field' do
    let(:builder) do
      HTTP::RequestBuilder.new
    end
    it 'should field' do
      expect { builder.field('key', 'value') }.not_to raise_error
    end
    it 'should not field' do
      expect { builder.field('KEY', 'VALUE') }.to raise_error HTTP::Error::MalformedRequestError
      expect { builder.field(':key', 'value') }.to raise_error HTTP::Error::MalformedRequestError
      expect { builder.field(':path', '') }.to raise_error HTTP::Error::MalformedRequestError
      expect { builder.field('connection', 'keep-alive') }.to raise_error HTTP::Error::MalformedRequestError
      expect { builder.field(':authority', 'localhost:8888') }.not_to raise_error
      expect { builder.field(':authority', 'localhost:8888') }.to raise_error HTTP::Error::MalformedRequestError
    end
    it 'should not field with invalid name' do
      ['', 'a b', 'a:b', "a\0", "a\r\nb", "a\n", "a\x7f", "a\xff".b].each do |name|
        expect { builder.field(name, 'value') }.to raise_error HTTP::Error::MalformedRequestError
      end
    end
    it 'should not field with invalid value' do
      ["a\0b", "a\rb", "a\nb", ' a', "\ta", 'a ', "a\t"].each do |value|
        expect { builder.field('key', value) }.to raise_error HTTP::Error::MalformedRequestError
      end
      expect { builder.field(':method', "GET\r\n") }.to raise_error HTTP::Error::MalformedRequestError
    end
    it 'should not field with connection-specific name' do
      %w[proxy-connection keep-alive transfer-encoding upgrade].each do |name|
        expect { builder.field(name, 'value') }.to raise_error HTTP::Error::MalformedRequestError
      end
    end
    it 'should field with valid value' do
      ['', 'a b', "a\tb", "\xff".b].each do |value|
        expect { builder.field('key', value) }.not_to raise_error
      end
    end
  end

  context 'build' do
    let(:request) do
      HTTP::RequestBuilder.build(pseudo_fields(method: 'get', scheme: 'http', path: '/', authority: 'localhost:8888'), { 'key' => ['value'] }, '')
    end
    it 'should build' do
      expect(request).to be_kind_of HTTP::Request
      expect(request.method).to eq 'GET'
      expect(request.scheme).to eq 'http'
      expect(request.authority).to eq 'localhost:8888'
      expect(request.path).to eq '/'
      expect(request.query).to eq nil
      expect(request.fields).to eq({ 'key' => ['value'] })
      expect(request.content).to eq ''
    end

    let(:request_with_host) do
      HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/'), { 'host' => ['localhost:8888'] }, '')
    end
    it 'should build with host' do
      expect(request_with_host).to be_kind_of HTTP::Request
      expect(request_with_host.authority).to eq 'localhost:8888'
    end

    it 'should not build' do
      expect { HTTP::RequestBuilder.build(pseudo_fields(scheme: 'http', path: '/', authority: 'localhost:8888'), {}, '') }.to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/', authority: 'localhost:8888'), { 'content-length' => ['4'] }, '123') }
        .to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/'), {}, '') }.to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/', authority: 'localhost:8888'), { 'host' => ['example.com'] }, '') }
        .to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/'), { 'host' => ['localhost:8888', 'localhost:8888'] }, '') }
        .to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: '1http', path: '/', authority: 'localhost:8888'), {}, '') }
        .to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/', authority: 'user@localhost:8888'), {}, '') }
        .to raise_error HTTP::Error::MalformedRequestError
      expect { HTTP::RequestBuilder.build(pseudo_fields(method: 'GET', scheme: 'http', path: '/'), { 'host' => ['user@localhost:8888'] }, '') }
        .to raise_error HTTP::Error::MalformedRequestError
    end
  end

  context 'cookie' do
    let(:request) do
      builder = HTTP::RequestBuilder.new
      builder.fields([[':method', 'get'], [':scheme', 'http'], [':path', '/'], [':authority', 'localhost:8888']])
      builder.field('cookie', 'a=1')
      builder.field('cookie', 'b=2')
      builder.field('cookie', 'c=3')
      builder.field('cookie', 'd=4')
      builder.build('')
    end
    it 'should field' do
      expect(request.fields['cookie']).to eq ['a=1; b=2; c=3; d=4']
    end
  end
end
