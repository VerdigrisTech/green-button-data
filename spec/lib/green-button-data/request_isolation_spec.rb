require "spec_helper"
require "timeout"

describe "requests for different customers" do
  let(:model) { GreenButtonData::UsagePoint }
  let(:url_a) { "https://a.example.com/UsagePoint/" }
  let(:url_b) { "https://b.example.com/UsagePoint/" }

  def feed(url, id)
    %(<feed xmlns="http://www.w3.org/2005/Atom"><entry>) +
      %(<link rel="self" href="#{url}#{id}"/><content>) +
      %(<UsagePoint xmlns="http://naesb.org/espi"/></content></entry></feed>)
  end

  def client(url, token, ssl = nil)
    config = { base_url: url.sub("UsagePoint/", ""), usage_point_path: "UsagePoint/",
               subscription_path: "Subscription/" }

    GreenButtonData.connect(config) do |client|
      client.token = token
      client.ssl = ssl
    end
  end

  before do
    stub_request(:get, /a\.example\.com/).
      to_return status: 200, body: feed(url_a, 1)
    stub_request(:get, /b\.example\.com/).
      to_return status: 200, body: feed(url_b, 2)
  end

  describe "clients that share an options Hash" do
    it "send only their own token" do
      options = {}
      client(url_a, "token-a").usage_point options
      client(url_b, "token-b").usage_point options

      expect(a_request(:get, url_b).
        with(headers: { "Authorization" => "Bearer token-b" })).
        to have_been_made.once
    end

    it "do not change the Hash" do
      options = { subscription_id: 5, usage_point_id: 1 }.freeze
      client(url_a, "token-a", verify: true).usage_point options
      client(url_a, "token-a", verify: true).usage_point options

      expect(options).to eq subscription_id: 5, usage_point_id: 1
      expect(a_request(:get, "https://a.example.com/Subscription/5/UsagePoint/1/")).
        to have_been_made.twice
    end

    it "do not change the Hash for application information" do
      options = {}
      application = client url_a, "token-a", verify: true
      application.configuration.application_information_path = "ApplicationInformation/"
      application.application_information options

      expect(options).to be_empty
    end
  end

  describe "the last request of a resource class" do
    it "does not return the feed of the previous request" do
      model.all url_a, token: "token-a"
      expect(model.records.first.id).to eq "1"
      model.all url_b, token: "token-b"

      expect(model.records.first.id).to eq "2"
      expect(model.feed.entries.first.self).to eq "#{url_b}2"
    end

    it "does not return the previous feed after a request that failed" do
      model.all url_a, token: "token-a"
      model.records
      stub_request(:get, url_b).to_return status: 401
      expect { model.all url_b, token: "token-b" }.to raise_error(/Unauthorized/)

      expect { model.records }.to raise_error(/Unauthorized/)
    end

    it "does not use a Hash that the caller changed later" do
      options = { token: "token-a" }
      model.all url_a, options
      options[:token] = "token-b"
      model.records

      expect(a_request(:get, url_a).
        with(headers: { "Authorization" => "Bearer token-b" })).
        not_to have_been_made
    end

    it "does not use a URL or a token that the caller changed later" do
      url = url_a.dup
      token = "token-a".dup
      model.all url, token: token
      url.replace url_b
      token.replace "token-b"

      expect(model.records.first.id).to eq "1"
      expect(a_request(:get, url_a).
        with(headers: { "Authorization" => "Bearer token-a" })).
        to have_been_made.twice
      expect(a_request(:get, url_b)).not_to have_been_made
    end

    it "does not use a URI, SSL options, or a callable token that changed later" do
      uri = URI(url_a)
      ssl = { verify: true }
      current = "token-a"
      model.all uri, token: -> { current }, ssl: ssl
      uri.host.replace "b.example.com"
      ssl[:verify] = false
      current = "token-b"

      expect(model.records.first.id).to eq "1"
      expect(model.options[:ssl]).to eq(verify: true)
      expect(a_request(:get, url_a).
        with(headers: { "Authorization" => "Bearer token-a" })).
        to have_been_made.twice
    end

    it "is forgotten after a search with other credentials" do
      message = /a later .find used other credentials/
      current = nil
      callable = -> { current }

      [
        [{ token: "token-a" }, { token: "token-b" }],
        [{ token: "token-a" }, {}],
        [{ ssl: { verify: true } }, { ssl: { verify: false } }],
        [{ token: callable }, { token: callable }]
      ].each do |first, second|
        current = "token-a"
        model.all url_a, first
        current = "token-b"
        model.find "#{url_b}2", second

        expect { model.records }.to raise_error(message)
        expect { model.feed }.to raise_error(message)
      end
    end

    it "stays after a search with the same credentials" do
      key = OpenSSL::PKey::RSA.new(1024).to_der
      options = -> { { token: "token-a", ssl: { client_key: OpenSSL::PKey::RSA.new(key) } } }
      model.all url_a, options.call
      model.find "#{url_a}1", options.call

      expect(model.records.first.id).to eq "1"
    end

    it "is forgotten if a callable token of the next request fails" do
      failing = -> { raise "no token" }

      [:all, :find].each do |method|
        model.all url_a, token: "token-a"
        expect { model.public_send method, url_b, token: failing }.
          to raise_error("no token")
        expect { model.records }.to raise_error(/has no earlier request/)
      end
    end

    it "calls a callable token once and uses its result as text" do
      { nil => /\ABearer *\z/, 1234 => "Bearer 1234" }.each do |first, header|
        results = [first, "token-b", "token-c"]
        model.all url_a, token: -> { results.shift }
        model.records

        expect(results).to eq ["token-b", "token-c"]
        expect(a_request(:get, url_a).with(headers: { "Authorization" => header })).
          to have_been_made.twice
      end
    end

    it "does not use the text of a callable token that changed later" do
      token = "token-a".dup
      url = "https://a.example.com/MeterReading"
      usage_point = model.new(related_urls: { meter_reading: url })
      stub_request(:get, url).to_return do
        token.replace "token-b"
        { status: 200, body: feed(url_a, 1) }
      end
      usage_point.meter_readings token: -> { token }
      usage_point.meter_readings token: "token-b"

      token.replace "token-a"
      model.all url_a, token: -> { token }
      token.replace "token-b"
      model.records

      { url => 1, url_a => 2 }.each do |requested, times|
        expect(a_request(:get, requested).
          with(headers: { "Authorization" => "Bearer token-a" })).
          to have_been_made.times(times)
      end
      expect(a_request(:get, url).
        with(headers: { "Authorization" => "Bearer token-b" })).
        to have_been_made.once
    end

    it "stays after a search with the same SSL options in another order" do
      model.all url_a, ssl: { verify: true, verify_depth: 5 }
      model.find "#{url_a}1", ssl: { verify_depth: 5, verify: true }

      expect(model.records.first.id).to eq "1"
    end

    it "is not the request that a callable token made for itself" do
      callable = lambda do
        model.all url_a, token: "token-a"
        model.records
        "token-b"
      end

      model.all url_b, token: callable
      expect(model.records.first.id).to eq "2"

      model.all url_a, token: "token-c"
      model.find "#{url_b}2", token: callable
      expect { model.records }.to raise_error(/has no earlier request/)
    end

    it "is repeated once, or each time with the reload option" do
      model.all url_a, token: "token-a"
      expect(model.records).to equal model.records
      expect(a_request(:get, url_a)).to have_been_made.twice

      model.all url_a, token: "token-a", reload: true
      expect(model.records).not_to equal model.records
    end

    it "is separate for each thread" do
      model.all url_a, token: "token-a"
      Thread.new { model.all url_b, token: "token-b" }.join

      expect(model.url).to eq url_a
      expect(model.options[:token]).to eq "token-a"
      expect(model.records.first.id).to eq "1"
    end

    it "is separate for each fiber" do
      records = nil
      fiber = Fiber.new do
        model.all url_a, token: "token-a"
        Fiber.yield
        records = model.records
      end
      fiber.resume
      Fiber.new { model.all url_b, token: "token-b" }.resume
      fiber.resume

      expect(records.first.id).to eq "1"
    end

    it "explains that a thread has made no request" do
      model.all url_a, token: "token-a"
      message = Thread.new do
        begin
          model.records
        rescue RuntimeError => error
          error.message
        end
      end.value

      expect(message).to match(/UsagePoint has no earlier request in this thread/)
    end
  end

  it "work with a frozen configuration" do
    client = client url_a, "token-a"
    client.configuration.freeze

    expect(client.usage_point.first.id).to eq "1"
  end

  it "work for a class that only includes Fetchable" do
    own_class = Class.new do
      include GreenButtonData::Fetchable
      define_singleton_method(:name) { "UsagePoint" }
      attr_reader :attributes
      def initialize(attributes)
        @attributes = attributes
      end
    end

    expect(own_class.all(url_a).first.attributes[:id]).to eq "1"
  end

  it "do not take long for a time value with many digits" do
    epoch = 10**200_000
    Timeout.timeout(1) { 20.times { model.normalize_epoch epoch } }

    expect([10**12 - 1, 10**12, 10**14 - 1, 10**14].map { |n| model.normalize_epoch n }).
      to eq [10**12 - 1, 10**9, 10**11 - 1, 10**9]
  end

  it "do not put the token or SSL options in the URL if the keys are strings" do
    # Rails gives options with string keys that can also be read as symbols
    options = { "token" => "token-a", "ssl" => { "verify" => true } }
    options.default_proc = ->(hash, key) { hash[key.to_s] if key.is_a? Symbol }
    model.all url_a, options

    expect(a_request(:get, url_a).
      with(headers: { "Authorization" => "Bearer token-a" })).
      to have_been_made.once
  end

  it "keep the port of a configured URL" do
    configuration = GreenButtonData::Configuration.new

    configuration.application_information_url = "https://a.example.com:8443/App/"
    expect(configuration.application_information_url).
      to eq "https://a.example.com:8443/App/"

    configuration.authorization_url = "https://a.example.com/Authorization/"
    expect(configuration.authorization_url).
      to eq "https://a.example.com/Authorization/"
    expect(configuration.base_url).to eq "https://a.example.com"
  end
end
