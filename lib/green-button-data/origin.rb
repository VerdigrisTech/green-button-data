require 'uri'

module GreenButtonData
  ##
  # Keeps requests on the addresses that the application chose.
  #
  # An origin is the scheme, host, and port of a URL. Links in a feed and IDs of
  # resources are data from outside, so they must not move a request, and the
  # access token in it, to another origin.
  module Origin
    # More levels of encoding than this have no use in an ID
    MAX_DECODINGS = 5

    ##
    # Returns the origin of +url+, for example "https://api.example.com:443"
    def self.of(url)
      uri = URI.parse url.to_s

      unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
        raise ArgumentError.new "An HTTP or HTTPS URL with a host is required"
      end

      "#{uri.scheme}://#{uri.host}:#{uri.port}".downcase
    end

    ##
    # Appends the ID of a resource to +base+, which can come from a configured
    # path without a slash at the end
    def self.join_id(base, id)
      base = URI.parse base.to_s
      base.path += '/' unless base.path.end_with? '/'

      below base, URI.join(base, "#{id}/")
    end

    ##
    # Returns +url+ if it is below +base+. Raises an error if an ID in it leads
    # to another origin or to another path, such as that of another customer, or
    # back to +base+, which lists all resources. An ID with "?" or "#" would cut
    # off the rest of the path.
    def self.below(base, url)
      base_uri = URI.parse base.to_s
      uri = URI.parse url.to_s
      directory = base_uri.path[/.*\//] || '/'
      path = uri.path.to_s
      cut_off = (uri.query && !base_uri.query) || (uri.fragment && !base_uri.fragment)

      unless of(url) == of(base) && !cut_off && path.start_with?(directory) &&
             names_resource?(path[directory.length..-1])
        raise ArgumentError.new "A resource ID cannot contain ? or #, or lead " +
                                "outside the URL of the resource"
      end

      url
    end

    ##
    # Returns whether +path+ leads to a resource, and not to the list of all
    # resources or to a directory above it. Servers can decode a path more than
    # once, so each level of encoding is checked.
    def self.names_resource?(path)
      path = path.b

      (MAX_DECODINGS + 1).times do
        misleading = readings(path).any? do |segments|
          segments.all?(&:empty?) || !(segments & ['.', '..']).empty?
        end
        return false if misleading || path.include?("\0")

        encoded = path
        path = encoded.gsub(/%\h\h/) { |code| code[1, 2].hex.chr }
        return true if path == encoded
      end

      false
    end
    private_class_method :names_resource?

    ##
    # Returns the segments of +path+ in each way that a server can read them.
    # Some servers read a backslash as a slash, some end the path at a decoded
    # "?" or "#", and some remove the part of a segment after a semicolon.
    def self.readings(path)
      [path, path[/\A[^?#]*/]].uniq.flat_map do |text|
        [text.split('/'), text.split(/[\/\\]/)]
      end.map { |segments| segments.map { |segment| segment[/\A[^;]*/] } }
    end
    private_class_method :readings

    ##
    # Returns the absolute URL of a +link+ from the feed at +source+. Raises an
    # error if the link leads to an origin that is not in +trusted+. If the feed
    # has no link, +configured+ is true and +link+ is the configured URL.
    def self.follow(link, source, trusted, configured: false)
      url = URI.join(source.to_s, link).to_s

      unless [source, *trusted].any? { |allowed| of(allowed) == of(url) }
        leads = configured ? 'has no link, and the configured URL leads' : 'links'
        raise "The feed from #{of source} #{leads} to #{of url}. To allow this, " +
              "add that origin to trusted_origins in the configuration"
      end

      url
    end
  end
end
