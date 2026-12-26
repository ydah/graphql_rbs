# typed: true

module WebSocket
  module Driver
    def self.client(socket, options = {}); end
  end
end

module Faraday
  class ConnectionFailed < StandardError; end
  class SSLError < StandardError; end
  class TimeoutError < StandardError; end

  module Multipart
    class Middleware; end

    class FilePart
      def initialize(io, content_type, filename); end
    end
  end
end

# Sorbet's own definition lacks these.
class Fiber
  sig { params(blocking: T::Boolean, storage: T.untyped, block: T.untyped).void }
  def initialize(blocking: false, storage: true, &block); end

  sig { returns(Fiber) }
  def kill; end
end

module ActiveSupport
  module Notifications
    sig { params(name: String, payload: T::Hash[Symbol, T.untyped], block: T.proc.params(payload: T::Hash[Symbol, T.untyped]).returns(T.untyped)).returns(T.untyped) }
    def self.instrument(name, payload, &block); end
  end
end
