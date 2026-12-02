#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'lib/ws_server'
require_relative 'lib/room_manager'

port = (ENV['PORT'] || 3000).to_i
host = ENV['HOST'] || '0.0.0.0'
public_dir = File.expand_path('public', __dir__)

manager = Kabooz::RoomManager.new

server = Kabooz::HttpWsServer.new(
  host: host,
  port: port,
  public_dir: public_dir,
  on_message: ->(conn, text) { manager.handle_message(conn, text) },
  on_close: ->(conn) { manager.handle_close(conn) },
  on_api: ->(method, path, body) { manager.handle_api(method, path, body) }
)

trap('INT') do
  puts "\nShutting down Kabooz server..."
  server.stop
  exit 0
end

trap('TERM') do
  server.stop
  exit 0
end

server.start
