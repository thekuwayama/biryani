require_relative '../spec_helper'

RSpec.describe Connection do
  context 'do_recv_dispatch' do
    let(:conn) do
      Connection.new(Ractor.make_shareable(Stream::Spawner.new(Ractor.shareable_proc { |_, res| res.status = 200 })))
    end

    let(:streams_ctx) do
      conn.instance_variable_get(:@streams_ctx)
    end

    let(:fragment) do
      HPACK::Encoder.new(4_096).encode([[':method', 'GET'], [':scheme', 'http'], [':path', '/'], [':authority', 'localhost']])
    end

    let(:unknown) do
      Frame::Unknown.new(0xbb, 0, 1, 'unknown')
    end

    it 'should ignore unknown frames on an idle stream' do
      expect(conn.do_recv_dispatch(unknown)).to eq []
      expect(streams_ctx[1]).to be_nil
      expect(streams_ctx.last_stream_id).to eq 0
    end

    it 'should ignore unknown frames while receiving DATA' do
      conn.do_recv_dispatch(Frame::Headers.new(true, false, 1, nil, nil, fragment, nil))
      expect(conn.do_recv_dispatch(unknown)).to eq []
      expect(conn.do_recv_dispatch(Frame::Data.new(true, 1, 'data', nil))).to eq []
      expect(streams_ctx[1].half_closed_remote?).to eq true
    end

    it 'should ignore unknown frames while sending DATA' do
      conn.do_recv_dispatch(Frame::Headers.new(true, true, 1, nil, nil, fragment, nil))
      Connection.transition_stream_state_send(Frame::Headers.new(true, false, 1, nil, nil, '', nil), streams_ctx)
      expect(conn.do_recv_dispatch(unknown)).to eq []
      expect(streams_ctx[1].closed?).to eq false
    end

    it 'should ignore unknown frames on a closed stream' do
      conn.do_recv_dispatch(Frame::Headers.new(true, true, 1, nil, nil, fragment, nil))
      Connection.transition_stream_state_send(Frame::Headers.new(true, true, 1, nil, nil, '', nil), streams_ctx)
      expect(conn.do_recv_dispatch(unknown)).to eq []
      expect(streams_ctx[1].closed?).to eq true
    end

    it 'should not ignore unknown frames in the middle of a field block' do
      conn.do_recv_dispatch(Frame::Headers.new(false, true, 1, nil, nil, fragment, nil))
      [0, 1, 3].each do |stream_id|
        errors = conn.do_recv_dispatch(Frame::Unknown.new(0xbb, 0, stream_id, 'unknown'))
        expect(errors.length).to eq 1
        expect(errors.first).to be_a ConnectionError
        expect(errors.first.goaway(1).error_code).to eq ErrorCode::PROTOCOL_ERROR
      end
    end

    let(:interleaved_frames) do
      [
        Frame::Data.new(false, 1, 'data', nil),
        Frame::Data.new(true, 1, 'data', nil),
        Frame::Headers.new(true, true, 1, nil, nil, fragment, nil),
        Frame::Priority.new(1, 0, 16),
        Frame::RstStream.new(1, ErrorCode::CANCEL),
        Frame::PushPromise.new(true, 1, 2, fragment, nil),
        Frame::WindowUpdate.new(1, 10)
      ]
    end

    def expect_protocol_error(conn, frame)
      errors = conn.do_recv_dispatch(frame)
      expect(errors.length).to eq 1
      expect(errors.first).to be_a ConnectionError
      expect(errors.first.goaway(1).error_code).to eq ErrorCode::PROTOCOL_ERROR
    end

    it 'should not accept frames other than CONTINUATION after HEADERS with END_STREAM' do
      conn.do_recv_dispatch(Frame::Headers.new(false, true, 1, nil, nil, fragment, nil))
      interleaved_frames.each { |frame| expect_protocol_error(conn, frame) }
    end

    it 'should not accept frames other than CONTINUATION after HEADERS without END_STREAM' do
      conn.do_recv_dispatch(Frame::Headers.new(false, false, 1, nil, nil, fragment, nil))
      interleaved_frames.each { |frame| expect_protocol_error(conn, frame) }
    end

    it 'should not accept frames other than CONTINUATION after trailer HEADERS' do
      conn.do_recv_dispatch(Frame::Headers.new(true, false, 1, nil, nil, fragment, nil))
      conn.do_recv_dispatch(Frame::Headers.new(false, true, 1, nil, nil, '', nil))
      interleaved_frames.each { |frame| expect_protocol_error(conn, frame) }
    end

    it 'should accept CONTINUATION' do
      conn.do_recv_dispatch(Frame::Headers.new(false, true, 1, nil, nil, fragment[0, 2], nil))
      expect(conn.do_recv_dispatch(Frame::Continuation.new(false, 1, fragment[2, 1]))).to eq []
      expect(conn.do_recv_dispatch(Frame::Continuation.new(true, 1, fragment[3..]))).to eq []
      expect(streams_ctx[1].half_closed_remote?).to eq true
    end
  end
end
