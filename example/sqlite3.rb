#!/usr/bin/env ruby

$LOAD_PATH << "#{__dir__}/../lib"

require 'json'
require 'socket'
require 'sqlite3'
require 'biryani'

DB_PATH = (ARGV[1] || '/tmp/sqlite3.db').freeze

module DB
  BUSY_TIMEOUT = 5_000 # milliseconds

  # @yieldparam db [SQLite3::Database]
  #
  # @return [Object] the value of the block
  def self.open
    SQLite3::Database.open(DB_PATH, results_as_hash: true) do |db|
      # Unlike `busy_timeout`, `busy_handler_timeout` releases the GVL while waiting for the lock.
      db.busy_handler_timeout = BUSY_TIMEOUT
      yield db
    end
  end
end

module App
  # @param req [Biryani::HTTP::Request]
  # @param res [Biryani::HTTP::Response]
  def self.call(req, res)
    status, body = DB.open { |db| dispatch(db, req) }

    res.status = status
    res.fields['content-type'] = ['application/json']
    res.content = JSON.generate(body)
  end

  # @param db [SQLite3::Database]
  # @param req [Biryani::HTTP::Request]
  #
  # @return [Integer] status
  # @return [Hash, Array<Hash>] body
  def self.dispatch(db, req)
    case req.method
    when 'POST'
      do_post(db, req)
    when 'GET'
      do_get(db, req)
    when 'PUT'
      do_put(db, req)
    when 'DELETE'
      do_delete(db, req)
    else
      [405, { error: 'HTTP Method not allowed' }]
    end
  end

  def self.do_post(db, req)
    name = parse_name(req)
    return [400, { error: 'not found `name`' }] if name.nil?

    db.execute('INSERT INTO users (name) VALUES (?);', [name])
    [201, { status: 'created' }]
  end

  def self.do_get(db, req)
    return [200, db.execute('SELECT id, name FROM users ORDER BY id;')] if req.uri.path == '/'

    user = db.get_first_row('SELECT id, name FROM users WHERE id = ?;', [parse_id(req)])
    return [404, { error: 'not found' }] if user.nil?

    [200, user]
  end

  def self.do_put(db, req)
    name = parse_name(req)
    return [400, { error: 'not found `name`' }] if name.nil?

    db.execute('UPDATE users SET name = ? WHERE id = ?;', [name, parse_id(req)])
    return [404, { error: 'not found' }] if db.changes.zero?

    [200, { status: 'ok' }]
  end

  def self.do_delete(db, req)
    db.execute('DELETE FROM users WHERE id = ?;', [parse_id(req)])
    return [404, { error: 'not found' }] if db.changes.zero?

    [200, { status: 'ok' }]
  end

  # @param req [Biryani::HTTP::Request]
  #
  # @return [Integer]
  def self.parse_id(req)
    req.uri.path.split('/').reject(&:empty?).first.to_i
  end

  # @param req [Biryani::HTTP::Request]
  #
  # @return [String, nil]
  def self.parse_name(req)
    user = JSON.parse(req.content)
    user['name']&.to_s if user.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end
end

DB.open { |db| db.execute('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT);') }

port = ARGV[0] || 8888
socket = TCPServer.new(port)

server = Biryani::Server.new(
  # @param req [Biryani::HTTP::Request]
  # @param res [Biryani::HTTP::Response]
  Ractor.shareable_proc do |req, res|
    App.call(req, res)
  end
)
server.run(socket)

# $ bundle exec ruby sqlite3.rb
# $ curl -v --http2-prior-knowledge http://localhost:8888 -X POST -H "Content-Type: application/json" -d '{"name":"Alice","age":18}'
# $ curl -v --http2-prior-knowledge http://localhost:8888/
# $ curl -v --http2-prior-knowledge http://localhost:8888/1 -X PUT -H "Content-Type: application/json" -d '{"name":"Bob","age":20}'
# $ curl -v --http2-prior-knowledge http://localhost:8888/
# $ curl -v --http2-prior-knowledge http://localhost:8888/1 -X DELETE
