require "spec_helper"

describe GreenButtonData::Fetchable do
  let(:url) { "https://services.greenbuttondata.org/UsagePoint" }
  let(:token) { "invented-token-1234" }
  let(:model) { GreenButtonData::UsagePoint }

  def error_message
    yield
    nil
  rescue => error
    [error.message, error.cause && error.cause.message].compact.join("\n")
  end

  describe "program output" do
    it "stays empty for a successful request" do
      stub_request(:get, url).
        with(headers: { "Authorization" => "Bearer #{token}" }).
        to_return status: 200, body: espi_usage_points

      expect { model.all url, token: token }.
        not_to output.to_stdout_from_any_process
    end

    it "does not include the token in warnings" do
      stub_request(:get, url).to_return status: 200, body: espi_usage_points

      expect { model.all url, token: token }.
        not_to output(/#{token}/).to_stderr_from_any_process
    end

    it "does not include secrets from the URL or the headers of a redirect" do
      stub_request(:get, url).with(query: { "access-token" => token }).
        to_return status: 302,
                  headers: {
                    "Location" => "#{url}?code=#{token}",
                    "Set-Cookie" => "session=#{token}"
                  }

      expect do
        expect(error_message { model.all url, access_token: token }).
          to eq "Status: 302"
      end.not_to output.to_stdout_from_any_process
    end
  end

  describe "error messages" do
    def server_error(body, token)
      stub_request(:get, url).to_return status: 500, body: body
      error_message { model.all url, token: token }
    end

    it "replace the token in the body of a server error" do
      expect(server_error("Authorization: Bearer #{token}\nfailed", token)).
        to eq "500 Server Error:\nAuthorization: Bearer [FILTERED]\nfailed"
    end

    it "replace every copy of the token" do
      expect(server_error("#{token} #{token}", token)).
        to eq "500 Server Error:\n[FILTERED] [FILTERED]"
    end

    it "replace a token from a Proc, a Symbol or a Hash" do
      expect(server_error("Bearer #{token}", -> { token })).
        to eq "500 Server Error:\nBearer [FILTERED]"
      expect(server_error("Bearer #{token}", token.to_sym)).
        to eq "500 Server Error:\nBearer [FILTERED]"
      expect(server_error("Bearer id=\"#{token}\"", { id: token })).
        to eq "500 Server Error:\nBearer [FILTERED]"
    end

    it "replace a token that is not ASCII in a binary body" do
      message = server_error("\xFF t\u00F6ken".b, "t\u00F6ken")

      expect(message.b).to eq "500 Server Error:\n\xFF [FILTERED]".b
    end

    it "replace a token that was read with a line break at the end" do
      expect(server_error("Bearer #{token}, failed", "#{token}\n")).
        to eq "500 Server Error:\nBearer [FILTERED], failed"
    end

    it "replace the token in a body with invalid characters" do
      message = server_error("\xFF #{token} \xE9", token)

      expect(message.b).to eq "500 Server Error:\n\xFF [FILTERED] \xE9".b
    end

    it "keep the encoding of the body" do
      message = server_error("caf\u00E9 #{token}", token)

      expect(message).to eq "500 Server Error:\ncaf\u00E9 [FILTERED]"
      expect(message.encoding).to eq Encoding::UTF_8
    end

    it "keep the body of a server error without a token" do
      expect(server_error("failed", nil)).to eq "500 Server Error:\nfailed"
      expect(server_error("failed", "")).to eq "500 Server Error:\nfailed"
    end

    it "do not include a token that contains a line break" do
      stub_request :get, url

      [
        "invented\ntoken", "invented\rtoken", "\ninvented-token",
        -> { "invented\ntoken" }
      ].each do |value|
        expect { model.all url, token: value }.to raise_error(ArgumentError) { |error|
          expect(error.message).to eq "Request token cannot include CR/LF"
          expect(error.cause).to be_nil
        }
      end
    end

    it "do not include a token of a type that is not supported" do
      expect { model.all url, token: [token] }.
        to raise_error ArgumentError, "Request token must be a string"
    end
  end
end
