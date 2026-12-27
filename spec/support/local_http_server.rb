require "socket"
require "tempfile"

##
# HTTP server on 127.0.0.1 that records the path of each request.
#
# It runs in its own process because libxml2 holds the Ruby interpreter lock
# while it waits for a response, so a thread in this process could not answer.
class LocalHTTPServer
  attr_reader :url

  def initialize(responses = {})
    @log = Tempfile.new "requests"
    server = TCPServer.new "127.0.0.1", 0
    @url = "http://127.0.0.1:#{server.addr[1]}"
    parent = Process.pid
    @pid = fork { serve server, responses, parent }
    server.close
  end

  def requested_paths
    File.readlines(@log.path).map(&:chomp)
  end

  def stop
    Process.kill :KILL, @pid
    Process.wait @pid
    @log.close!
  end

  private

  def serve(server, responses, parent)
    loop do
      # Stop if the test process ended without calling +stop+
      break unless Process.ppid == parent
      next unless IO.select [server], nil, nil, 1

      client = server.accept
      path = client.gets.to_s.split(" ")[1]
      nil until [nil, "\r\n"].include? client.gets

      File.open(@log.path, "a") { |file| file.puts path }

      body = responses.fetch path, ""
      client.write "HTTP/1.0 200 OK\r\nContent-Type: application/xml\r\n" +
                   "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
      client.close
    end
  ensure
    # Skip the exit handlers inherited from RSpec and SimpleCov
    exit! false
  end
end
