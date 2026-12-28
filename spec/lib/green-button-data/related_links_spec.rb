require "spec_helper"
require "timeout"

describe "links and IDs from a feed" do
  let(:base_url) { "https://api.example.com" }
  let(:other_url) { "https://other.example.com" }
  let(:token) { "invented-token-1234" }
  let(:model) { GreenButtonData::UsagePoint }

  let :client do
    GreenButtonData::Client.new(
      base_url: "#{base_url}/",
      usage_point_path: "UsagePoint/",
      subscription_path: "Subscription/"
    ).tap { |client| client.token = token }
  end

  def feed_with(*related, self_url: "#{base_url}/UsagePoint/1", id: "urn:uuid:1")
    links = related.map { |url| %(<link rel="related" href="#{url}"/>) }.join

    %(<feed xmlns="http://www.w3.org/2005/Atom"><entry><id>#{id}</id>) +
      %(<link rel="self" href="#{self_url}"/>#{links}<content>) +
      %(<UsagePoint xmlns="http://naesb.org/espi"/></content></entry></feed>)
  end

  def usage_point_with(*related)
    stub_request(:get, "#{base_url}/UsagePoint").
      to_return status: 200, body: feed_with(*related)

    model.all("#{base_url}/UsagePoint", token: token).first
  end

  before do
    @configuration = GreenButtonData.configuration
    GreenButtonData.configuration = GreenButtonData::Configuration.new
    stub_request(:get, /example\.com/).to_return status: 200, body: "<feed/>"
  end

  after { GreenButtonData.configuration = @configuration }

  describe "related links" do
    it "are followed with the token to the same scheme, host, and port" do
      link = "https://API.example.com:443/UsagePoint/1/MeterReading"
      usage_point_with(link).meter_readings token: token

      expect(a_request(:get, "#{base_url}/UsagePoint/1/MeterReading").
        with(headers: { "Authorization" => "Bearer #{token}" })).
        to have_been_made.once
    end

    it "are not followed to another scheme, host, or port" do
      [
        "#{other_url}/MeterReading",
        "http://api.example.com/MeterReading",
        "https://api.example.com:8443/MeterReading",
        "https://api.example.com@other.example.com/MeterReading",
        "//other.example.com/MeterReading"
      ].each do |link|
        usage_point = usage_point_with link

        expect { usage_point.meter_readings token: token }.
          to raise_error RuntimeError, /links to .*trusted_origins/
        expect { usage_point.meter_readings 1, token: token }.
          to raise_error RuntimeError, /links to .*trusted_origins/
        expect { usage_point.meter_readings }.to raise_error RuntimeError
      end

      expect(a_request(:get, /MeterReading/)).not_to have_been_made
    end

    it "do not put the token or the path of the link in the error" do
      usage_point = usage_point_with "#{other_url}/secret/MeterReading"

      expect { usage_point.meter_readings token: token }.to raise_error { |error|
        expect(error.message).to include "https://other.example.com:443"
        expect(error.message).not_to match(/secret|#{token}/)
      }
    end

    it "are resolved against the address of the feed if they are relative" do
      usage_point_with("/UsagePoint/1/MeterReading").meter_readings token: token

      expect(a_request(:get, "#{base_url}/UsagePoint/1/MeterReading")).
        to have_been_made.once
    end

    it "are followed to an origin that the global configuration trusts" do
      GreenButtonData.configuration.trusted_origins = [other_url]
      usage_point_with("#{other_url}/MeterReading").meter_readings token: token

      expect(a_request(:get, "#{other_url}/MeterReading").
        with(headers: { "Authorization" => "Bearer #{token}" })).
        to have_been_made.once
    end

    it "use the trusted origins of the client that made the request" do
      stub_request(:get, "#{base_url}/UsagePoint/").
        to_return status: 200, body: feed_with("#{other_url}/MeterReading")

      GreenButtonData.configuration.trusted_origins = [other_url]
      expect { client.usage_point.first.meter_readings token: token }.
        to raise_error RuntimeError, /trusted_origins/

      client.configuration.trusted_origins = [other_url]
      client.usage_point.first.meter_readings token: token
      expect(a_request(:get, "#{other_url}/MeterReading")).
        to have_been_made.once
    end

    it "can lead back from a trusted origin to the origin of the first feed" do
      GreenButtonData.configuration.trusted_origins = [other_url]
      stub_request(:get, "#{other_url}/UsagePoint").to_return status: 200,
        body: feed_with("#{base_url}/MeterReading",
                        self_url: "#{other_url}/UsagePoint/2")

      usage_point_with("#{other_url}/UsagePoint").usage_points(token: token).
        first.meter_readings token: token

      expect(a_request(:get, "#{base_url}/MeterReading")).to have_been_made.once
    end

    it "do not send the trusted origins to the server" do
      model.all "#{base_url}/UsagePoint", trusted_origins: [other_url]

      expect(a_request(:get, "#{base_url}/UsagePoint")).to have_been_made.once
    end

    it "are not restricted for an entry that the application creates" do
      model.new(related_urls: { meter_reading: "#{other_url}/MeterReading" }).
        meter_readings token: token

      expect(a_request(:get, "#{other_url}/MeterReading")).
        to have_been_made.once
    end

    it "are fetched again for a caller with other credentials" do
      link = "#{base_url}/UsagePoint/1/MeterReading"
      usage_point = usage_point_with link
      readings = usage_point.meter_readings token: "token-a"

      expect(usage_point.meter_readings(token: "token-a")).to equal readings
      expect(usage_point.meter_readings).to equal readings
      expect(usage_point.inspect).not_to include "token-a"
      stub_request(:get, /MeterReading/).to_return status: 401

      [{ token: "token-b" }, { ssl: { verify: false } }].each do |options|
        expect { usage_point.meter_readings options }.to raise_error(/Unauthorized/)
        expect { usage_point.meter_readings 1, options }.to raise_error(/Unauthorized/)
      end
      expect(usage_point.meter_readings(token: "token-a")).to equal readings
    end

    it "are fetched again with the reload option" do
      usage_point = usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      readings = usage_point.meter_readings token: token

      expect(usage_point.meter_readings(token: token, reload: true)).
        not_to equal readings
    end

    it "are fetched again if they were fetched without credentials" do
      usage_point = usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      readings = usage_point.meter_readings

      expect(usage_point.meter_readings).to equal readings
      expect(usage_point.meter_readings(token: token)).not_to equal readings
    end

    it "stay separate for copies of an entry" do
      usage_point = usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      readings = usage_point.meter_readings token: "token-a"
      copy = usage_point.dup
      other_readings = copy.meter_readings token: "token-b"

      expect(usage_point.meter_readings(token: "token-a")).to equal readings
      expect(copy.meter_readings(token: "token-b")).to equal other_readings
      expect(usage_point.meter_readings(token: "token-b")).not_to equal readings
    end

    it "stay with their credentials if another thread fetches at the same time" do
      usage_point = usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      names = %w(token-a token-b)
      allow(GreenButtonData::MeterReading).to receive(:all) do |_, options|
        Thread.pass
        GreenButtonData::ModelCollection.new << options[:token]
      end

      wrong = names.map { |name|
        Thread.new do
          2_000.times.count do
            usage_point.meter_readings(token: name).to_a != [name]
          end
        end
      }.map(&:value)

      expect(wrong).to eq [0, 0]
    end

    it "can be set by the application" do
      readings = GreenButtonData::ModelCollection.new
      usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      usage_point = model.new(meter_readings: readings)

      expect(usage_point.meter_readings(token: token)).to equal readings
    end

    it "do not change a collection that the application set" do
      readings = GreenButtonData::ModelCollection.new
      url = "#{base_url}/UsagePoint/1/MeterReading"
      usage_point_with url
      usage_point = model.new(meter_readings: readings, related_urls: { meter_reading: url })
      copy = usage_point.dup
      reading = usage_point.meter_readings 7, token: "token-a"

      expect(usage_point.meter_readings(token: "token-a").to_a).to eq [reading]
      expect(copy.meter_readings(token: "token-b").to_a).to eq []
    end

    it "do not mix resources that were fetched with different credentials" do
      usage_point = usage_point_with "#{base_url}/UsagePoint/1/MeterReading"
      first = usage_point.meter_readings token: "token-a"
      usage_point.meter_readings 7, token: "token-b"

      expect(usage_point.meter_readings(token: "token-b")).not_to equal first
      expect(usage_point.meter_readings(token: "token-a")).not_to equal first
      expect(a_request(:get, "#{base_url}/UsagePoint/1/MeterReading").
        with(headers: { "Authorization" => "Bearer token-a" })).
        to have_been_made.twice
    end

    it "do not replace methods of the class" do
      klass = Class.new GreenButtonData::Entry
      entry = klass.new related_urls: {
        class: "#{base_url}/class", methods: "#{base_url}/methods",
        meter_reading: "#{base_url}/MeterReading"
      }

      expect(klass.instance_method(:class).owner).to eq Kernel
      expect(klass.instance_method(:methods).owner).to eq Kernel
      expect(entry).to respond_to :meter_readings
      expect(entry.class_url).to eq "#{base_url}/class"
    end

    it "do not replace the methods that find a configured URL" do
      GreenButtonData.configure do |config|
        config.base_url = "#{base_url}/"
        config.meter_reading_path = "MeterReading/"
      end
      usage_point = usage_point_with "#{base_url}/configured", "#{base_url}/MeterReading"
      usage_point.meter_reading_url = nil
      usage_point.meter_readings token: token

      expect(a_request(:get, "#{base_url}/MeterReading/")).to have_been_made.once
    end

    it "are not named in the error if the URL comes from the configuration" do
      GreenButtonData.configure do |config|
        config.base_url = "#{other_url}/"
        config.meter_reading_path = "MeterReading/"
      end
      usage_point = usage_point_with "#{base_url}/MeterReading"
      usage_point.meter_reading_url = nil

      expect { usage_point.meter_readings token: token }.to raise_error RuntimeError,
        /has no link, and the configured URL leads to .*other.*trusted_origins/
      expect(a_request(:get, /MeterReading/)).not_to have_been_made
    end

    it "do not change which summaries another usage point fetches" do
      usage_point_with "#{base_url}/UsagePoint/1/ElectricPowerUsageSummary"
      usage_point_with("#{base_url}/UsagePoint/1/UsageSummary").
        usage_summaries token: token

      expect(a_request(:get, "#{base_url}/UsagePoint/1/UsageSummary")).
        to have_been_made.once
    end
  end

  describe "trusted origins" do
    it "must be HTTP or HTTPS URLs" do
      ["other.example.com", "ftp://other.example.com", "https:///"].each do |origin|
        expect { GreenButtonData.configuration.trusted_origins = [origin] }.
          to raise_error ArgumentError, /HTTP or HTTPS/
      end
    end
  end

  describe "IDs" do
    it "do not send the token of a client to another origin" do
      ["#{other_url}/x", "//other.example.com/x", "http://api.example.com/x"].each do |id|
        expect { client.usage_point id }.to raise_error ArgumentError, /resource ID/
        expect { client.usage_point 1, subscription_id: id }.
          to raise_error ArgumentError, /resource ID/
      end

      expect(a_request(:any, /./)).not_to have_been_made
    end

    it "do not lead to the path of another customer" do
      client.configuration.bulk_path = "Batch/Bulk"
      client.configuration.retail_customer_path = "Batch/RetailCustomer"

      ["../../6/UsagePoint/1", "/Subscription/6/UsagePoint/1", "..", "%2E%2e/6",
       "x%2F..%2F..%2F6", "x/../../6", "..;/..;/6", "..%3B/6", "%252e%252e/6",
       "..%00/6", "x%5C..%5C6", "%25%32%65%25%32%65/6", "%2525252525252e/6",
       ".", "x/..", "", "./", "x/../", ";", "%2F", "%2E",
       ";%2F1", ";x%2F1", "%00../%00../6", "%3Bx%5C1", "%5C", "..%3F", "%23x",
       "a%3F/..%252F..%252F6", "#{base_url}/Subscription/6/UsagePoint/1"].each do |id|
        expect { client.usage_point id, subscription_id: 5 }.
          to raise_error ArgumentError, /resource ID/
      end

      ["../6/1", "", "?", "/", "%3Fx", "..%3F"].each do |id|
        expect { client.interval_block_bulk subscription_id: 5, bulk_file_id: id }.
          to raise_error ArgumentError, /resource ID/
      end

      expect { client.interval_block_bulk subscription_id: "../6", bulk_file_id: 1 }.
        to raise_error ArgumentError, /resource ID/
      expect { client.retail_customer subscription_id: "../Bulk/6/1" }.
        to raise_error ArgumentError, /resource ID/
      usage_point = usage_point_with "/Subscription/5/MeterReading"
      expect { usage_point.meter_readings "../../6/MeterReading/1", token: token }.
        to raise_error ArgumentError, /resource ID/
      expect(a_request(:any, /6|Bulk/)).not_to have_been_made
    end

    it "are checked for each kind of resource" do
      client.configuration.meter_reading_path = "MeterReading/"
      client.configuration.interval_block_path = "IntervalBlock/"
      ids = { subscription_id: 5, usage_point_id: 1, meter_reading_id: 2 }

      expect { client.meter_reading "../../../6/x", ids }.
        to raise_error ArgumentError, /resource ID/
      expect { client.interval_block "../../../6/x", ids }.
        to raise_error ArgumentError, /resource ID/

      GreenButtonData.configuration = client.configuration
      usage_point = usage_point_with "#{base_url}/MeterReading"
      usage_point.meter_reading_url = nil
      expect { usage_point.meter_readings "../Subscription/6", token: token }.
        to raise_error ArgumentError, /resource ID/
      expect(a_request(:any, /6/)).not_to have_been_made
    end

    it "replace the subscription ID in the URL of a retail customer" do
      GreenButtonData.configuration = configuration = client.configuration
      configuration.retail_customer_path = "Batch/RetailCustomer"
      url = "#{base_url}/Batch/RetailCustomer"
      stub_request(:get, /RetailCustomer/).to_return status: 200, body: "<feed/>"
      customer = GreenButtonData::RetailCustomer

      ["5", "7"].each do |id|
        customer.find id, subscription_id: 5, token: token
        expect(a_request(:get, "#{url}/#{id}/")).to have_been_made.once
      end
      ["../Bulk", "/Subscription/6", "5/../../Bulk"].each do |id|
        expect { customer.find id, subscription_id: 5, token: token }.
          to raise_error ArgumentError, /resource ID/
      end
    end

    it "are checked if a configured path has no slash at the end" do
      GreenButtonData.configuration = configuration = client.configuration
      kinds = [:application_information, :authorization, :interval_block,
               :local_time_parameters, :meter_reading, :reading_type, :subscription,
               :usage_point]
      kinds.each { |kind| configuration.send "#{kind}_path=", "espi/#{kind}" }
      configuration.usage_point_path = "UsagePoint"

      kinds.each do |kind|
        by_kind = [:interval_block, :meter_reading, :usage_point].include? kind
        url = ->(id) { configuration.send "#{kind}_url", by_kind ? { "#{kind}_id": id } : id }

        expect(url.call(1)).to eq "#{url.call(nil)}/1/"
        ["/Subscription/6/UsagePoint/1", "../Subscription/6", "/espi/x/1",
         "#{base_url}/Subscription/6/UsagePoint/1"].each do |id|
          expect { url.call id }.to raise_error ArgumentError, /resource ID/
        end
      end

      ids = { subscription_id: 5, usage_point_id: 1 }
      expect(configuration.usage_point_url ids).
        to eq "#{base_url}/espi/subscription/5/UsagePoint/1/"
      expect { model.find "/Subscription/6/UsagePoint/1", token: token }.
        to raise_error ArgumentError, /resource ID/
      expect { client.usage_point "/Subscription/6/UsagePoint/1" }.
        to raise_error ArgumentError, /resource ID/
      usage_point = usage_point_with "#{base_url}/espi/meter_reading"
      usage_point.meter_reading_url = nil
      expect { usage_point.meter_readings "/Subscription/6/x", token: token }.
        to raise_error ArgumentError, /resource ID/
      expect(a_request(:any, /6/)).not_to have_been_made
    end

    it "do not cut off the rest of the path" do
      client.configuration.bulk_path = "Batch/Bulk"

      ["5?", "5?x", "5#x"].each do |id|
        expect { client.usage_point 1, subscription_id: id }.
          to raise_error ArgumentError, /resource ID/
        expect { client.interval_block_bulk subscription_id: id, bulk_file_id: 1 }.
          to raise_error ArgumentError, /resource ID/
      end
    end

    it "can be used with a relative link of an entry that the application creates" do
      GreenButtonData.configure do |config|
        config.base_url = "#{base_url}/"
        config.meter_reading_path = "MeterReading/"
      end
      model.new(related_urls: { meter_reading: "/espi/MeterReading" }).
        meter_readings 3, token: token

      expect(a_request(:get, "#{base_url}/espi/MeterReading/3/")).
        to have_been_made.once
    end

    it "can contain more than one path segment" do
      client.usage_point "a..b/c=="

      expect(a_request(:get, "#{base_url}/UsagePoint/a..b/c==/")).
        to have_been_made.once
    end

    it "can contain a semicolon or encoded characters" do
      client.usage_point "a;b/100%25%20.5/c%252Fd/e%3Ff%23g%5Ch"

      expect(a_request(:get, "#{base_url}/UsagePoint/a;b/100%25%20.5/c%252Fd/e%3Ff%23g%5Ch/")).
        to have_been_made.once
    end

    it "are checked quickly if they are long" do
      Timeout.timeout(5) do
        expect { client.usage_point "%25" + "25" * 200_000 }.
          to raise_error ArgumentError, /resource ID/
      end
    end

    it "are appended to a relative link" do
      usage_point_with("/MeterReading").meter_readings 1, token: token

      expect(a_request(:get, "#{base_url}/MeterReading/1").
        with(headers: { "Authorization" => "Bearer #{token}" })).
        to have_been_made.once
    end

    it "do not send the token of a resource class to another origin" do
      GreenButtonData.configure do |config|
        config.base_url = "#{base_url}/"
        config.usage_point_path = "UsagePoint/"
      end

      ["//other.example.com/x", "//other.example.com/UsagePoint/1"].each do |id|
        expect { model.find id, token: token }.
          to raise_error ArgumentError, /resource ID/
      end

      expect(a_request(:any, /./)).not_to have_been_made
    end
  end

  it "can use a URL that the application sets, if its origin is trusted" do
    usage_point = usage_point_with "#{base_url}/MeterReading"
    usage_point.meter_reading_url = "#{other_url}/MeterReading"

    expect { usage_point.meter_readings token: token }.to raise_error(/trusted_origins/)
    usage_point.meter_readings token: token, trusted_origins: [other_url]
    expect(a_request(:get, "#{other_url}/MeterReading")).to have_been_made.once
  end

  it "do not add credentials of the request to the entry" do
    stub_request(:get, /example\.com/).to_return status: 200, body: feed_with
    entry = model.all("https://user:secret@api.example.com/UsagePoint?key=secret").first

    expect(entry.inspect).not_to include "secret"
  end

  it "do not add credentials of a trusted origin to the entry" do
    stub_request(:get, /example\.com/).to_return status: 200, body: feed_with
    trusted = "https://user:secret@other.example.com/?key=secret"
    entry = model.all("#{base_url}/UsagePoint", trusted_origins: [trusted]).first
    expect(entry.inspect).not_to include "secret"

    client.configuration.trusted_origins = [trusted]
    expect(client.usage_point.first.inspect).not_to include "secret"
  end

  it "can be used with an old summary URL that the application sets" do
    script = 'require "logger"; require "green-button-data"; ' +
             'print GreenButtonData::UsagePoint.new(electric_power_usage_summary_url: "x").usage_summary_url'

    # In a new process, because an earlier feed can define the method
    expect(IO.popen([RbConfig.ruby, "-W0", "-Ilib", "-e", script], &:read)).to eq "x"
  end

  it "do not call a class that is not a resource" do
    expect(usage_point_with("#{base_url}/Client", "#{base_url}/Configuration")).
      not_to respond_to(:clients)
  end

  describe "long links" do
    def expect_fast(feed)
      stub_request(:get, "#{base_url}/UsagePoint").to_return status: 200, body: feed

      Timeout.timeout(5) { model.all "#{base_url}/UsagePoint", token: token }
    end

    it "are read quickly if an ID has many digits" do
      expect_fast feed_with(self_url: "#{base_url}/UsagePoint/#{"1" * 40}!")
    end

    it "are read quickly if a path has many numbers" do
      expect_fast feed_with("#{base_url}#{"/1" * 100_000}!")
    end

    it "are read quickly if a name has many capital letters" do
      expect_fast feed_with("#{base_url}/#{"A" * 200_000}")
    end
  end

  it "keep IDs with commas complete" do
    entry = expect_id "1,436,684,400,000"
    expect(entry.id).to eq "1,436,684,400,000"
  end

  def expect_id(id)
    stub_request(:get, "#{base_url}/UsagePoint").to_return status: 200,
      body: feed_with(self_url: "#{base_url}/UsagePoint/#{id}")

    model.all("#{base_url}/UsagePoint").first
  end
end
