# frozen_string_literal: true

require 'socket'
require 'digest/sha1'
require 'base64'
require 'json'
require 'uri'

module Kabooz
  # Minimal, zero-dependency HTTP + RFC 6455 WebSocket server using Ruby stdlib.
  # Compatible with Ruby 2.6 through Ruby 3.3+.
  class WebSocketConnection
    attr_reader :id, :meta

    def initialize(socket, id)
      @socket = socket
      @id = id
      @meta = {}
      @write_mutex = Mutex.new
      @closed = false
    end

    def closed?
      @closed
    end

    def send_json(obj)
      send_text(JSON.generate(obj))
    end

    def send_text(str)
      send_frame(0x1, str.dup.force_encoding('BINARY'))
    end

    def send_pong(payload = '')
      send_frame(0xA, payload.dup.force_encoding('BINARY'))
    end

    def close
      return if @closed
      @closed = true
      begin
        send_frame(0x8, '')
      rescue StandardError
        # ignore write errors on close
      end
      begin
        @socket.close
      rescue StandardError
        # ignore
      end
    end

    private

    def send_frame(opcode, data)
      return if @closed && opcode != 0x8
      @write_mutex.synchronize do
        header = [0x80 | opcode].pack('C')
        len = data.bytesize
        if len < 126
          header << [len].pack('C')
        elsif len < 65_536
          header << [126, len].pack('Cn')
        else
          header << [127, len].pack('CQ>')
        end
        @socket.write(header + data)
      end
    rescue StandardError
      @closed = true
    end
  end

  class HttpWsServer
    WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

    MIME_TYPES = {
      '.html' => 'text/html; charset=utf-8',
      '.css'  => 'text/css; charset=utf-8',
      '.js'   => 'application/javascript; charset=utf-8',
      '.json' => 'application/json; charset=utf-8',
      '.svg'  => 'image/svg+xml',
      '.png'  => 'image/png',
      '.ico'  => 'image/x-icon',
      '.txt'  => 'text/plain; charset=utf-8'
    }.freeze

    def initialize(host: '0.0.0.0', port: 3000, public_dir:, on_open: nil, on_message: nil, on_close: nil, on_api: nil)
      @host = host
      @port = port
      @public_dir = File.expand_path(public_dir)
      @on_open = on_open
      @on_message = on_message
      @on_close = on_close
      @on_api = on_api
      @conn_seq = 0
      @seq_mutex = Mutex.new
      @running = false
    end

    def start
      @server = TCPServer.new(@host, @port)
      @running = true
      puts "Kabooz server listening on http://#{@host}:#{@port}"
      $stdout.flush

      while @running
        begin
          client = @server.accept
        rescue IOError, Errno::EBADF
          break
        end

        Thread.new(client) do |sock|
          handle_client(sock)
        end
      end
    end

    def stop
      @running = false
      @server.close if @server && !@server.closed?
    end

    private

    def next_conn_id
      @seq_mutex.synchronize do
        @conn_seq += 1
        "ws_#{@conn_seq}"
      end
    end

    def handle_client(sock)
      request_line = sock.gets
      return sock.close if request_line.nil?

      method, raw_path, = request_line.strip.split(' ', 3)
      return sock.close if method.nil? || raw_path.nil?

      headers = {}
      while (line = sock.gets)
        line = line.strip
        break if line.empty?
        k, v = line.split(':', 2)
        headers[k.downcase.strip] = v.strip if k && v
      end

      if headers['upgrade'] && headers['upgrade'].downcase == 'websocket'
        handle_websocket(sock, headers)
      else
        handle_http(sock, method, raw_path, headers)
      end
    rescue StandardError => e
      warn "[Server] Client error: #{e.class}: #{e.message}"
      begin
        sock.close unless sock.closed?
      rescue StandardError
        # ignore
      end
    end

    def handle_http(sock, method, raw_path, headers)
      uri = URI.parse(raw_path)
      path = uri.path

      body = ''
      content_len = headers['content-length'].to_i
      body = sock.read(content_len) if content_len > 0

      if path == '/health'
        write_http(sock, 200, 'application/json', JSON.generate({ ok: true, service: 'kabooz' }))
        return
      end

      if path.start_with?('/api/') && @on_api
        status, payload = @on_api.call(method, path, body)
        write_http(sock, status, 'application/json', JSON.generate(payload))
        return
      end

      # Serve static files from public_dir (with SPA fallback for /room/XXXX)
      rel = path == '/' || path.start_with?('/room/') ? 'index.html' : path.sub(%r{\A/+}, '')
      full_path = File.expand_path(File.join(@public_dir, rel))

      unless full_path.start_with?(@public_dir) && File.file?(full_path)
        write_http(sock, 404, 'text/plain; charset=utf-8', 'Not Found')
        return
      end

      ext = File.extname(full_path).downcase
      mime = MIME_TYPES[ext] || 'application/octet-stream'
      content = File.binread(full_path)
      write_http(sock, 200, mime, content)
    ensure
      begin
        sock.close unless sock.closed?
      rescue StandardError
        # ignore
      end
    end

    def write_http(sock, status, content_type, body)
      reason = { 200 => 'OK', 400 => 'Bad Request', 404 => 'Not Found', 500 => 'Internal Server Error' }[status] || 'OK'
      resp = +"HTTP/1.1 #{status} #{reason}\r\n"
      resp << "Content-Type: #{content_type}\r\n"
      resp << "Content-Length: #{body.bytesize}\r\n"
      resp << "Cache-Control: no-cache\r\n"
      resp << "Connection: close\r\n\r\n"
      sock.write(resp)
      sock.write(body)
    end

    def handle_websocket(sock, headers)
      ws_key = headers['sec-websocket-key']
      return sock.close if ws_key.nil?

      accept_key = Base64.strict_encode64(Digest::SHA1.digest(ws_key + WS_GUID))
      handshake = +"HTTP/1.1 101 Switching Protocols\r\n"
      handshake << "Upgrade: websocket\r\n"
      handshake << "Connection: Upgrade\r\n"
      handshake << "Sec-WebSocket-Accept: #{accept_key}\r\n\r\n"
      sock.write(handshake)

      conn = WebSocketConnection.new(sock, next_conn_id)
      @on_open.call(conn) if @on_open

      loop do
        frame = read_ws_frame(sock)
        break if frame.nil?

        opcode, payload = frame
        case opcode
        when 0x1 # Text frame
          text = payload.force_encoding('UTF-8')
          @on_message.call(conn, text) if @on_message
        when 0x8 # Close frame
          break
        when 0x9 # Ping frame
          conn.send_pong(payload)
        when 0xA # Pong frame
          # no-op
        end
      end
    ensure
      conn.close if conn
      @on_close.call(conn) if conn && @on_close
    end

    def read_ws_frame(sock)
      first2 = read_exact(sock, 2)
      return nil if first2.nil?

      b1, b2 = first2.bytes
      opcode = b1 & 0x0F
      masked = (b2 & 0x80) != 0
      len = b2 & 0x7F

      if len == 126
        ext = read_exact(sock, 2)
        return nil if ext.nil?
        len = ext.unpack1('n')
      elsif len == 127
        ext = read_exact(sock, 8)
        return nil if ext.nil?
        len = ext.unpack1('Q>')
      end

      # Guard against oversized frames (max 1 MB)
      return nil if len > 1_048_576

      mask_key = masked ? read_exact(sock, 4) : nil
      return nil if masked && mask_key.nil?

      payload = len > 0 ? read_exact(sock, len) : +''
      return nil if payload.nil?

      if masked
        mask_bytes = mask_key.bytes
        unmasked = +''
        payload.bytes.each_with_index do |byte, i|
          unmasked << (byte ^ mask_bytes[i & 3]).chr
        end
        payload = unmasked
      end

      [opcode, payload]
    end

    def read_exact(sock, n)
      buf = +''
      while buf.bytesize < n
        chunk = sock.read(n - buf.bytesize)
        return nil if chunk.nil? || chunk.empty?
        buf << chunk
      end
      buf
    end
  end
end
