# typed: true

module WebSocket
  module Driver
    def self.client(socket, options = {}); end
  end
end

module Faraday
  module Multipart
    class Middleware; end

    class FilePart
      def initialize(io, content_type, filename); end
    end
  end
end
