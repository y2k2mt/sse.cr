require "http"
require "mime/media_type"
require "./event_message"

module HTTP::ServerSentEvents
  class Handler
    include HTTP::Handler

    struct EventStream
      getter last_event_id : String?

      DEFAULT_EVENT_SOURCE_KEY = "_default"

      def initialize(@io : IO, @last_event_id = nil)
        @event_sources = {} of String => -> EventMessage?
      end

      def source(key : String = DEFAULT_EVENT_SOURCE_KEY, &event_source : -> EventMessage?) : EventStream
        @event_sources[key] = event_source
        self
      end

      private def sink(message : EventMessage)
        message.id.try do |id|
          @io.puts "id: #{id}"
        end
        message.retry.try do |retry|
          @io.puts "retry: #{retry}"
        end
        message.event.try do |event|
          @io.puts "event: #{event}"
        end
        message.data.each do |data|
          @io.puts "data: #{data}"
        end
        @io.puts
        begin
          @io.flush
        rescue e : IO::Error
          LOG.debug { e.inspect }
        end
      end

      def run
        mutex = Mutex.new
        @event_sources.each do |event_name, event_source|
          spawn do
            loop do
              event_source.try &.call.try do |message|
                if event_name != DEFAULT_EVENT_SOURCE_KEY
                  message = message.copy_with(event: event_name)
                end
                mutex.synchronize do
                  sink message
                end
              end
            end
          end
        end
        sleep
      end
    end

    def initialize(&@proc : EventStream, Server::Context -> EventStream)
    end

    def call(context)
      request = context.request
      if acceptable_request? request
        response = context.response
        response.content_type = "text/event-stream"
        response.headers["Cache-Control"] = "no-cache"
        response.headers["Connection"] = "keep-alive"
        response.upgrade do |io|
          stream = EventStream.new(io, request.headers["Last-Event-ID"]?)
          @proc.call(stream, context).run
          io.close
        end
      else
        call_next context
      end
    end

    private def acceptable_request?(request)
      accept = request.headers["Accept"]? || return true
      matched_specificity = -1
      matched_quality = 0.0

      split_accept_header(accept).each do |range|
        media_type = MIME::MediaType.parse?(range)
        next unless media_type

        specificity = event_stream_specificity(media_type)
        next unless specificity

        quality = accept_quality(media_type)
        next unless quality

        if specificity > matched_specificity
          matched_specificity = specificity
          matched_quality = quality
        elsif specificity == matched_specificity && quality > matched_quality
          matched_quality = quality
        end
      end

      matched_quality > 0.0
    end

    private def event_stream_specificity(media_type : MIME::MediaType) : Int32?
      case {media_type.type, media_type.sub_type}
      when {"text", "event-stream"}
        2
      when {"text", "*"}
        1
      when {"*", "*"}
        0
      end
    end

    private def accept_quality(media_type : MIME::MediaType) : Float64?
      quality_value = media_type["q"]? || return 1.0
      quality = quality_value.to_f? || return
      return if quality < 0.0 || quality > 1.0

      quality
    end

    private def split_accept_header(accept : String) : Array(String)
      ranges = [] of String
      start = 0
      quoted = false
      escaped = false

      accept.to_slice.each_with_index do |byte, index|
        if escaped
          escaped = false
        elsif quoted && byte == '\\'.ord
          escaped = true
        elsif byte == '"'.ord
          quoted = !quoted
        elsif byte == ','.ord && !quoted
          ranges << accept.byte_slice(start, index - start)
          start = index + 1
        end
      end

      ranges << accept.byte_slice(start..)
      ranges
    end
  end
end

@[Deprecated("Use HTTP::ServerSentEvents::Handler instead")]
alias HTTP::ServerSentEventsHandler = HTTP::ServerSentEvents::Handler
