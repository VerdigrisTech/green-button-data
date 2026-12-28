module GreenButtonData
  module Relations
    MAX_RESOURCE_NAME_LENGTH = 100

    ##
    # Extracts related URLs from an Entry
    #
    # ==== Arguments
    #
    # * +entry+ - An instance of GreenButtonData::Parser::Entry
    def construct_related_urls(entry)
      related_urls = {}

      entry.related.each do |related_url|
        name = resource_name_from_link related_url
        related_urls[name.underscore.to_sym] = related_url if name
      end

      related_urls
    end

    def construct_links_hash(entry)
      {
        related: entry.related,
        self: entry.self,
        up: entry.up
      }
    end

    private

    # Returns the last path segment that is not a numeric ID. The link comes from
    # the feed, so this must stay fast for a link of any length.
    def resource_name_from_link(link)
      segments = link.to_s.split('/', -1).drop 1
      name = segments.reverse_each.find { |segment| segment !~ /\A\d+\z/ }

      if name && name.length <= MAX_RESOURCE_NAME_LENGTH
        name[/\A[a-zA-Z_]\w*\z/]
      end
    end
  end
end
