require "spec_helper"
require "stringio"
require "tempfile"
require "support/local_http_server"

# Nokogiri 1.17 and later expand entities in the SAX parser. Earlier versions
# report an error at the entity instead, so with those versions the examples for
# files and requests pass even if this module is not used.
describe GreenButtonData::Parser::SafeParsing do
  let(:marker) { "marker-text-from-local-file" }

  let :marker_file do
    Tempfile.new("marker").tap do |file|
      file.write marker
      file.flush
    end
  end

  let(:responses) { { "/entity" => marker, "/external.dtd" => external_dtd } }
  let(:external_dtd) { %(<!ENTITY external "#{marker}">) }
  let(:server) { LocalHTTPServer.new responses }

  # Other sax-machine handlers can be selected for the suite with HANDLER.
  around :each, :nokogiri do |example|
    selected = SAXMachine.handler
    begin
      SAXMachine.handler = :nokogiri
      example.run
    ensure
      SAXMachine.handler = selected
    end
  end

  after do
    server.stop
    marker_file.close!
  end

  def feed_xml(title, doctype = "")
    %(<?xml version="1.0" encoding="UTF-8"?>\n#{doctype}) +
      %(<feed xmlns="http://www.w3.org/2005/Atom"><id>urn:uuid:1</id>) +
      %(<title>#{title}</title></feed>)
  end

  let :file_entity_xml do
    feed_xml "&external;",
             %(<!DOCTYPE feed [<!ENTITY external SYSTEM "file://#{marker_file.path}">]>)
  end

  shared_examples "a feed without external content" do
    it "should not contain the external content" do
      expect(feed.title.to_s).not_to include marker
    end

    it "should parse the content before the entity" do
      expect(feed.id).to eq "urn:uuid:1"
    end
  end

  describe "external entities" do
    context "local file" do
      let(:feed) { GreenButtonData::Feed.parse file_entity_xml }

      it_behaves_like "a feed without external content"
    end

    context "local file, stream input" do
      let(:feed) { GreenButtonData::Feed.parse StringIO.new(file_entity_xml) }

      it_behaves_like "a feed without external content"
    end

    context "local file, UTF-16 input", :nokogiri do
      let :feed do
        xml = file_entity_xml.sub("UTF-8", "UTF-16").encode("UTF-16")
        GreenButtonData::Feed.parse xml
      end

      it_behaves_like "a feed without external content"
    end

    context "HTTP URL" do
      let :feed do
        GreenButtonData::Feed.parse feed_xml(
          "&external;",
          %(<!DOCTYPE feed [<!ENTITY external SYSTEM "#{server.url}/entity">]>)
        )
      end

      it_behaves_like "a feed without external content"

      it "should not send a request" do
        feed
        expect(server.requested_paths).to eq []
      end
    end

    context "external DTD in a parameter entity" do
      let :feed do
        GreenButtonData::Feed.parse feed_xml(
          "&external;",
          %(<!DOCTYPE feed [<!ENTITY % dtd SYSTEM "#{server.url}/external.dtd"> %dtd;]>)
        )
      end

      # Nokogiri before 1.17 stops at the parameter entity, so this context has
      # no example for the content that follows it.
      it "should not contain the external content" do
        expect(feed.title.to_s).not_to include marker
      end

      it "should not send a request" do
        feed
        expect(server.requested_paths).to eq []
      end
    end

    context "response from a remote endpoint" do
      let(:endpoint) { "https://services.greenbuttondata.org/UsagePoint" }
      let(:feed) { GreenButtonData::UsagePoint.fetch endpoint }

      before do
        stub_request(:get, endpoint).to_return status: 200, body: file_entity_xml
      end

      it_behaves_like "a feed without external content"
    end

    context "parser class called directly" do
      let :entry do
        GreenButtonData::Parser::Entry.parse(
          %(<!DOCTYPE entry [<!ENTITY external SYSTEM "file://#{marker_file.path}">]>) +
          %(<entry><link rel="self" href="/UsagePoint/1"/><id>&external;</id></entry>)
        )
      end

      it "should not contain the external content" do
        expect(entry.id.to_s).not_to include marker
      end

      it "should parse the content before the entity" do
        expect(entry.self).to eq "/UsagePoint/1"
      end
    end

    it "should be turned off in the Nokogiri parser", :nokogiri do
      expect_any_instance_of(Nokogiri::XML::SAX::ParserContext).
        to receive(:replace_entities=).with(false).and_call_original

      GreenButtonData::Feed.parse feed_xml("title")
    end

    it "should be turned off for every parser class" do
      parser_classes = GreenButtonData::Parser.constants.map do |name|
        GreenButtonData::Parser.const_get name
      end.grep(Class)

      expect(parser_classes).not_to be_empty
      expect(parser_classes).to all include(GreenButtonData::Parser::SafeParsing)
    end
  end

  describe "normal feed" do
    it "should parse escaped characters in text" do
      feed = GreenButtonData::Feed.parse feed_xml("A &amp; B &lt;1&gt; &#233; <![CDATA[c&d]]>")
      expect(feed.title).to eq "A & B <1> \u00e9 c&d"
    end

    it "should accept a document type declaration" do
      feed = GreenButtonData::Feed.parse feed_xml("title", "<!DOCTYPE feed>")
      expect(feed.title).to eq "title"
    end

    it "should parse entries" do
      feed = GreenButtonData::Feed.parse espi_usage_points
      expect(feed.entries.first).to be_a GreenButtonData::Parser::Entry
      expect(feed.entries.first.id).to start_with "urn:uuid:"
    end

    it "should keep ampersands in links" do
      feed = GreenButtonData::Feed.parse(
        %(<feed><link rel="self" href="/Batch?a=1&amp;b=2&#38;c=3&amp;lt=4"/>) +
        %(<entry><link rel="up" href="/UsagePoint?d=5&amp;e=6"/></entry></feed>)
      )

      expect(feed.feed_url).to eq "/Batch?a=1&b=2&c=3&lt=4"
      expect(feed.entries.first.up).to eq "/UsagePoint?d=5&e=6"
    end

    context "long links" do
      let(:padding) { "x" * 200 }

      def feed_with_links(*links)
        entries = links.map { |link| %(<entry><link rel="self" href="#{link}"/></entry>) }
        GreenButtonData::Feed.parse "<feed>#{entries.join}</feed>"
      end

      it "should keep different links of the same length apart" do
        feed = feed_with_links "/A?#{padding}&amp;a=1", "/B?#{padding}&amp;b=2", "/A?#{padding}&amp;a=1"

        expect(feed.entries.map(&:self)).to eq [
          "/A?#{padding}&a=1", "/B?#{padding}&b=2", "/A?#{padding}&a=1"
        ]
      end

      it "should not share a string between entries" do
        feed = feed_with_links "/A?#{padding}&amp;a=1", "/A?#{padding}&amp;a=1"
        feed.entries.first.self << "changed"

        expect(feed.entries.last.self).to eq "/A?#{padding}&a=1"
      end

      it "should convert a repeated value only once" do
        handler = GreenButtonData::Parser::SafeParsing::Handler.new GreenButtonData::Parser::Feed.new
        first, second = Array.new(2) { "/Batch?#{padding}&#38;b=2" }

        expect(first).to receive(:gsub).once.and_call_original
        expect(second).not_to receive(:gsub)

        handler.start_element "link", [["href", first]]
        handler.start_element "link", [["href", second]]
      end
    end

    it "should report parse errors to the callback" do
      errors = []
      GreenButtonData::Parser::Feed.new.parse "<feed><title>a</feed>", ->(error) { errors << error }
      expect(errors).not_to be_empty
    end
  end
end
