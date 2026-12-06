require "../spec_helper"

private def call_handler_with_accept(accept : String?) : Tuple(String?, Bool)
  headers = HTTP::Headers.new
  headers["Accept"] = accept if accept
  request = HTTP::Request.new("GET", "/", headers)
  response = HTTP::Server::Response.new(IO::Memory.new)
  context = HTTP::Server::Context.new(request, response)
  called_next = false

  handler = HTTP::ServerSentEvents::Handler.new do |event_stream, _|
    event_stream
  end
  handler.next = ->(_context : HTTP::Server::Context) do
    called_next = true
    nil
  end
  handler.call(context)

  {response.headers["Content-Type"]?, called_next}
end

describe HTTP::ServerSentEvents::Handler do
  it "accepts event streams listed in the Accept header" do
    [
      "text/plain, text/event-stream",
      "text/event-stream; q=0.5",
      "text/event-stream; foo=\"a,b\"",
      "text/*",
      "*/*",
      nil,
    ].each do |accept|
      call_handler_with_accept(accept).should eq({"text/event-stream", false})
    end
  end

  it "uses the most specific Accept range and rejects zero quality" do
    [
      "text/plain",
      "text/event-stream;q=0",
      "text/event-stream;q=0, */*;q=1",
    ].each do |accept|
      call_handler_with_accept(accept).should eq({nil, true})
    end
  end

  it "receive 3 events" do
    counter = 0
    server = HTTP::Server.new [
      (HTTP::ServerSentEvents::Handler.new do |event_stream, _|
        event_stream.source do
          sleep 1.seconds
          counter += 1
          first_event = counter.to_s
          counter += 1
          second_event = counter.to_s
          HTTP::ServerSentEvents::EventMessage.new(
            data: [first_event, second_event],
          )
        end
      end),
    ]
    port = Random.rand(40000..65535)
    spawn do
      server.bind_tcp "127.0.0.1", port
      server.listen
    end
    channel = Channel(Array(String)).new
    event_source = HTTP::ServerSentEvents::EventSource.new("http://localhost:#{port}/events/")
    spawn do
      event_source.on_message do |message|
        channel.send(message.data)
      end
      event_source.run
    end
    3.times do
      actual = channel.receive
      actual.size.should eq 2
      (actual[1].to_i - actual[0].to_i).should eq 1
    end
    event_source.stop
    server.close
  end

  it "receive all events" do
    server = HTTP::Server.new [
      (HTTP::ServerSentEvents::Handler.new do |event_stream, _|
        event_stream.source("usermessage") do
          sleep 1.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43e",
            data: ["foo", "bar"],
            retry: 2000,
          )
        end
      end),
    ]
    port = Random.rand(40000..65535)
    spawn do
      server.bind_tcp "127.0.0.1", port
      server.listen
    end
    channel = Channel(HTTP::ServerSentEvents::EventMessage).new
    event_source = HTTP::ServerSentEvents::EventSource.new("http://localhost:#{port}/all/")
    spawn do
      event_source.on_message do |message|
        channel.send(message)
      end
      event_source.run
    end
    3.times do
      actual = channel.receive
      actual.id.should eq "43e"
      actual.retry.should eq 2000
      actual.event.should eq "usermessage"
      actual.data.size.should eq 2
      actual.data[0].should eq "foo"
      actual.data[1].should eq "bar"
    end
    event_source.stop
    server.close
  end

  it "receive multiple events" do
    server = HTTP::Server.new [
      (HTTP::ServerSentEvents::Handler.new do |event_stream, _|
        event_stream.source("57f") do
          sleep 1.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43e",
            data: ["foo", "bar"],
            retry: 2000,
          )
        end.source("67g") do
          sleep 1.3.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43g",
            data: ["baz", "qux"],
            retry: 1000,
          )
        end
      end),
    ]
    port = Random.rand(40000..65535)
    spawn do
      server.bind_tcp "127.0.0.1", port
      server.listen
    end
    channel = Channel(HTTP::ServerSentEvents::EventMessage).new
    event_source = HTTP::ServerSentEvents::EventSource.new("http://localhost:#{port}/all/")

    spawn do
      event_source.on_message do |message|
        channel.send(message)
      end
      event_source.run
    end
    8.times do |i|
      case i
      when 0
        actual = channel.receive
        actual.event.should eq "57f"
        actual.retry.should eq 2000
        actual.data.size.should eq 2
        actual.data[0].should eq "foo"
        actual.data[1].should eq "bar"
      when 1
        actual = channel.receive
        actual.event.should eq "67g"
        actual.retry.should eq 1000
        actual.data.size.should eq 2
        actual.data[0].should eq "baz"
        actual.data[1].should eq "qux"
      when 2
        actual = channel.receive
        actual.event.should eq "57f"
      when 3
        actual = channel.receive
        actual.event.should eq "67g"
      when 4
        actual = channel.receive
        actual.event.should eq "57f"
      when 5
        actual = channel.receive
        actual.event.should eq "67g"
      when 6
        actual = channel.receive
        actual.event.should eq "57f"
        # '57f' pass '67g'
      when 7
        actual = channel.receive
        actual.event.should eq "57f"
      end
    end

    event_source.stop
    server.close
  end

  it "receive prallel events" do
    server = HTTP::Server.new [
      (HTTP::ServerSentEvents::Handler.new do |event_stream, _|
        event_stream.source("57f") do
          sleep 1.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43e",
            data: ["foo", "bar"],
            retry: 2000,
          )
        end.source("67g") do
          sleep 1.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43g",
            data: ["baz", "qux"],
            retry: 1000,
          )
        end
      end),
    ]
    port = Random.rand(40000..65535)
    spawn do
      server.bind_tcp "127.0.0.1", port
      server.listen
    end
    channel = Channel(HTTP::ServerSentEvents::EventMessage).new
    event_source = HTTP::ServerSentEvents::EventSource.new("http://localhost:#{port}/all/")

    spawn do
      event_source.on_message do |message|
        channel.send(message)
      end
      event_source.run
    end
    8.times do
      actual = channel.receive
      if actual.event == "57f"
        actual.retry.should eq 2000
        actual.data.size.should eq 2
        actual.data[0].should eq "foo"
        actual.data[1].should eq "bar"
      elsif actual.event == "67g"
        actual.retry.should eq 1000
        actual.data.size.should eq 2
        actual.data[0].should eq "baz"
        actual.data[1].should eq "qux"
      else
        raise "Wrong event? #{actual}"
      end
    end
  end

  it "receive prallel events with default event" do
    server = HTTP::Server.new [
      (HTTP::ServerSentEvents::Handler.new do |event_stream, _|
        event_stream.source do
          sleep 2.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43e",
            data: ["foo", "bar"],
            retry: 2000,
          )
        end.source("67g") do
          sleep 1.seconds
          HTTP::ServerSentEvents::EventMessage.new(
            id: "43g",
            data: ["baz", "qux"],
            retry: 1000,
          )
        end
      end),
    ]
    port = Random.rand(40000..65535)
    spawn do
      server.bind_tcp "127.0.0.1", port
      server.listen
    end
    channel = Channel(HTTP::ServerSentEvents::EventMessage).new
    event_source = HTTP::ServerSentEvents::EventSource.new("http://localhost:#{port}/all/")

    spawn do
      event_source.on_message do |message|
        channel.send(message)
      end
      event_source.run
    end
    8.times do
      actual = channel.receive
      if actual.id == "43e"
        actual.event.should be_nil
        actual.retry.should eq 2000
        actual.data.size.should eq 2
        actual.data[0].should eq "foo"
        actual.data[1].should eq "bar"
      elsif actual.id == "43g"
        actual.event.should eq "67g"
        actual.retry.should eq 1000
        actual.data.size.should eq 2
        actual.data[0].should eq "baz"
        actual.data[1].should eq "qux"
      else
        raise "Wrong id? #{actual}"
      end
    end
  end
end
