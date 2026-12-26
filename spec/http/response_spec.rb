require_relative '../spec_helper'

RSpec.describe HTTP::Response do
  it 'should validate' do
    expect { HTTP::Response.new(600, {}, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
    expect { HTTP::Response.new(200, { "\x00key" => 'value' }, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
    expect { HTTP::Response.new(200, { 'key:' => 'value' }, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
    expect { HTTP::Response.new(200, { 'key' =>  "one\ntwo" }, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
    expect { HTTP::Response.new(200, { 'key' =>  ' value' }, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
    expect { HTTP::Response.new(200, { 'key' =>  "value\t" }, nil).validate }.to raise_error HTTP::Error::InvalidResponseError
  end
end

RSpec.describe HTTP::ResponseParser do
  it 'should parse multibyte content as binary' do
    res = HTTP::Response.new(200, {}, 'あ' * 10)
    _, data = HTTP::ResponseParser.new(res).parse(HPACK::Encoder.new(4_096))
    expect(data).to eq ('あ' * 10).b
    expect(data.length).to eq 30
    expect(res.content.encoding).to eq Encoding::UTF_8
  end
end
