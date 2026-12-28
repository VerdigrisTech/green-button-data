require 'uri'

module GreenButtonData
  module Fetchable
    def self.included(base)
      base.extend ClassMethods
    end

    module ClassMethods
      include Relations
      include Utilities

      ##
      # Returns all entries
      #
      # ==== Arguments
      #
      # * +url+ (OPTIONAL) - URL to fetch from. If not supplied, it defaults to
      #                      the URLs in configuration.
      # * +options+ - Options hash
      def all(url = nil, options = nil)
        # Forget the previous request, which can belong to another customer
        request_state.clear

        if url.is_a?(Hash)
          # Assume it is an options Hash
          options = url
          url = nil
        end

        url ||= url_path_prefix url_options(options)

        # Keep copies, because the caller can change its own objects later.
        # Replace everything, because a callable token can make its own request.
        options = copy_options options
        request_state.replace url: url.to_s.dup, options: options

        return populate_models(fetch(url, options), url, options)
      end

      ##
      # Returns the first item in the ModelCollection from all entries returned
      # by the API endpoint
      #
      # ==== Arguments
      #
      # * +url+ (OPTIONAL) - URL to fetch from. If not supplied, it defaults to
      #                      the URLs in configuration.
      # * +options+ - Options hash
      def first(url = nil, options = nil)
        return all(url, options).first
      end

      ##
      # Finds an entry that matches the {id} in the URL of the form:
      # https://services.greenbuttondata.org/DataCustodian/espi/1_1/resource/{model_name}/{id}
      #
      # ==== Arguments
      #
      # * +id+ - ID of the entry content. URL matching a single entry content
      #          can be supplied in place of ID.
      # * +url+ (OPTIONAL) - If specified, this URL is used to fetch data in
      #                      place of global configuration.
      # * +options+ - Options hash
      #
      # ==== Examples
      #
      # The following fetches data identically.
      #
      # ReadingType.find(1, token: "12345678-1024-2048-abcdef001234") # use global config
      # ReadingType.find("https://services.greenbuttondata.org/DataCustodian/espi/1_1/resource/ReadingType/1", token: "12345678-1024-2048-abcdef001234") # override global config and use specific url
      def find(id = nil, options = nil)
        # Forget the previous request, which can belong to another customer,
        # unless this one uses the same credentials
        previous = request_state.dup
        request_state.clear
        options = copy_options options

        same = credentials_in(previous[:options]) == credentials_in(options)
        request_state.replace(same ? previous : {})

        # If +id+ argument is a URL, set the url
        url = if id =~ /\A#{URI::regexp}\z/
          id
        else
          path_prefix = url_path_prefix url_options(options)
          # This URL already ends with an ID, which the ID to find replaces
          path_prefix = path_prefix[/.*\//] if class_name == 'RetailCustomer'

          Origin.join_id(path_prefix, id).to_s
        end

        return populate_models(fetch(url, options), url, options).first
      end

      def last(url = nil, options = nil)
        return all(url, options).last
      end

      def fetch(url = nil, options = nil)
        url or raise ArgumentError.new "url is required to fetch data"

        connection_options = {}

        options ||= {}
        connection_options[:ssl] = options[:ssl] if options[:ssl]

        conn = Faraday.new connection_options do |connection|
          connection.adapter Faraday.default_adapter
        end
        credentials = set_bearer_token conn, options[:token] if options[:token]

        response = conn.get do |req|
          req.url url
          req.params = build_query_params options
        end

        if response.status == 200
          GreenButtonData::Feed.parse response.body
        elsif response.status == 401
          raise "Unauthorized API call; check authorization token and try again"
        elsif response.status == 500
          body = filter_credentials response.body, credentials
          raise "500 Server Error:\n#{body}"
        else
          raise "Status: #{response.status}"
        end
      end

      def feed
        if !reload? && request_state[:feed]
          request_state[:feed]
        else
          request_state[:feed] = fetch url, options
        end
      end

      def records
        if !reload? && request_state[:records]
          request_state[:records]
        else
          request_state[:records] = populate_models(feed, url, options)
        end
      end

      def options
        request_state[:options]
      end

      def url
        request_state[:url]
      end

      private

      # The last request of this class. Each thread and each fiber has its own,
      # because they can work for different customers at the same time.
      def request_state
        states = (Thread.current[:green_button_data_requests] ||= {})
        states[self] ||= {}
      end

      def reload?
        url or raise "#{name} has no earlier request in this thread or fiber, " +
                     "or a later .find used other credentials. Call #{name}.all first"

        options && options[:reload]
      end

      # Sets the Authorization header and returns the credentials in it. Faraday
      # and Net::HTTP include the token in their messages for the errors that
      # are raised here.
      def set_bearer_token(conn, token)
        case token
        when String, Symbol, Hash, Proc
          conn.authorization :Bearer, token
        else
          raise ArgumentError.new "Request token must be a string"
        end

        header = conn.headers['Authorization'].strip
        if header =~ /[\r\n]/
          raise ArgumentError.new "Request token cannot include CR/LF"
        end

        header.sub(/\ABearer */, '')
      end

      # Some servers repeat the request headers in their error pages
      def filter_credentials(text, credentials)
        return text if text.nil? || credentials.to_s.empty?

        # Compare bytes, because the two encodings can be incompatible
        text.b.gsub(credentials.b, '[FILTERED]').force_encoding text.encoding
      end

      def class_name
        self.name.split('::').last
      end

      def resource_from_url(url)
        # Matches resource name in URL (e.g. ApplicationInformation)
        resource = '([a-zA-Z]+)'

        # Matches Base 64 encoded resource ID used by PG&E for MeterReading
        # resource identifier
        base64_id = '\w+=*'

        # Matches numeric ID with thousands separator in commas used for
        # UsageSummary IDs for PG&E endpoints but also matches traditional
        # digits without comma separator
        num_id = '(\d[\d,]*)'

        # Matches GUID as the resource ID used mainly by PG&E for
        # ApplicationInformation resource identifier
        guid = '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}' +
                '-[0-9A-Fa-f]{12}'

        # Identifier can be any of the above patterns
        identifier = "(#{base64_id}|#{num_id}|#{guid})"

        /\/(#{resource}|#{resource}\/#{identifier})\/*\z/.match(url)
      end

      def usage_point_id_from_url(url)
        usage_point = 'UsagePoint\/(.*?)\/'
        /(#{usage_point})/.match(url)
      end

      def valid_resources
        [
          'applicationinformation',
          'authorization',
          'customer',
          'customeraccount',
          'customeragreement',
          'electricpowerusagesummary',
          'intervalblock',
          'localtimeparameters',
          'meter',
          'readingtype',
          'servicelocation',
          'usagepoint',
          'usagesummary'
        ]
      end

      def valid_resource?(resource)
        resource.downcase =~ /(#{valid_resources.join('|')})/
      end

      def type_match_class?(type)
        class_name_mapping = {
          'Customer' => 'RetailCustomer',
          'ServiceLocation' => 'RetailCustomer',
          'CustomerAccount' => 'RetailCustomer',
          'CustomerAgreement' => 'RetailCustomer',
          'Meter' => 'RetailCustomer',
          'ElectricPowerUsageSummary' => 'UsageSummary'
        }
        type == class_name || (class_name_mapping.has_key?(type) && class_name_mapping[type] == class_name)
      end

      def infer_content_from(entry, resource)
        return nil unless valid_resource? resource
        entry.content.send resource.underscore
      end

      def each_entry_content(feed)
        entry_content = nil

        feed.entries.each do |entry|
          match_data = resource_from_url(entry.self)

          unless match_data.nil?
            id = match_data[4] || entry.id
            type = match_data[2] || match_data[3]
            next unless type_match_class?(type)

            entry_content = infer_content_from entry, type
            match_usage_point_id = usage_point_id_from_url(entry.self)
            usage_point_id = match_usage_point_id[2] unless match_usage_point_id.nil?
            yield id, entry_content, entry, usage_point_id
          end
        end
      end

      def populate_models(feed, url, options)
        models = GreenButtonData::ModelCollection.new

        each_entry_content feed do |id, content, entry, usage_point_id|
          attributes_hash = attributes_to_hash(content)
          attributes_hash[:id] = id
          attributes_hash[:usage_point_id] = usage_point_id
          attributes_hash[:links] = construct_links_hash entry
          attributes_hash[:related_urls] = construct_related_urls entry
          model = self.new attributes_hash

          if model.is_a? Entry
            model.send :remember_source, url, options && options[:trusted_origins]
          end

          models << model
        end

        return models
      end

      def build_query_params(options)
        params = {}
        not_sent = ['ssl', 'token', 'subscription_id', 'trusted_origins']

        options.each do |key, value|
          if key == :published_min || key == :published_max
            if value.respond_to? :to_time
              value = value.to_time.to_i
            end
          end

          unless not_sent.include? key.to_s
            params[key.to_s.dasherize] = value
          end
        end

        return params
      end

      def url_options(options)
        url_options = {}

        options.each do |key, value|
          if /_id$/ =~ key
            url_options[key] = value
          end
        end

        return url_options
      end

      def url_path_prefix(options)
        if options.keys.size > 0
          GreenButtonData.configuration.send(
            "#{class_name.underscore}_url", options
          )
        else
          GreenButtonData.configuration.send "#{class_name.underscore}_url"
        end
      end
    end # ClassMethods
  end # Fetchable
end # GreenButtonData
