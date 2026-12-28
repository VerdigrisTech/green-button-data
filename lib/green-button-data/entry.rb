module GreenButtonData
  class Entry
    include Fetchable
    include Utilities

    attr_reader :id, :usage_point_id
    attr_accessor :token

    def initialize(attributes)
      # Automagically sets instance variables from attribute hash parsed from
      # the GreenButtonData::Parser classes
      init_instance_vars attributes

      # Handle relations via related_urls
      @related_urls.is_a?(Hash) and @related_urls.each do |key, value|
        self.instance_variable_set :"@#{key}_url", value
        singleton_class.class_eval do
          attr_accessor "#{key}_url".to_sym
        end

        # Define accessor methods from pluralized resource names. The names come
        # from the feed, so other names must not replace methods of this class.
        define_attr_accessors key if resource_class? key
      end
    end # initialize

    protected

    def get_enum_symbol(enum, value)
      if value.is_a? Numeric
        enum[value]
      else
        value
      end
    end

    private

    def init_instance_vars(attributes)
      attributes.each do |key, value|
        self.instance_variable_set :"@#{key}", value
      end
    end

    # Stores where this entry came from. The links in it are followed only to
    # the same origin and to the trusted origins. Credentials and parameters in
    # the URLs are left out, because an application can store or print the entry.
    def remember_source(url, trusted_origins)
      @_source = url.to_s.sub(/[?#].*/m, '').sub(/\A([^\/]*\/\/)[^\/]*@/, '\1')
      @_trusted_origins = trusted_origins &&
                          Array(trusted_origins).map { |origin| Origin.of origin }
    end

    def resource_class?(resource)
      name = klazz_name(resource.to_s.camelize).split('::').last

      return false unless name =~ /\A[A-Z]\w*\z/ &&
                          GreenButtonData.const_defined?(name, false)

      klazz = GreenButtonData.const_get name, false
      klazz.is_a?(Class) && klazz < Entry
    end

    def define_attr_accessors(resource)
      self.class.send :define_method, "#{resource.to_s.pluralize}" do |*args|
        id = args[0]
        options = args[1]

        # Make the ID argument optional
        options ||= if id.is_a?(Hash)
          id
        else
          {}
        end

        if id.is_a?(Numeric) || id.is_a?(String) || id.is_a?(Symbol)
          get_or_fetch_entry id, resource, options
        else
          get_or_fetch_collection resource, options
        end
      end
    end

    def klazz_name(name)
      str = "GreenButtonData::#{name}"
      str.gsub! /ElectricPowerUsageSummary/, 'UsageSummary'
      return str
    end

    def get_or_fetch_collection(resource, options = {})
      klazz = class_from_name klazz_name(resource.to_s.camelize)
      options = copy_options options
      collection = kept_collection resource, options

      if options[:reload] || !collection
        collection = klazz.all(*related_request(klazz, resource, options))
        keep_collection resource, options, collection
      end

      return collection
    end

    def get_or_fetch_entry(id, resource, options = {})
      klazz = class_from_name klazz_name(resource.to_s.camelize)
      options = copy_options options
      collection = kept_collection resource, options

      # Try returning cached results first
      collection and instance = collection.find_by_id(id)
      cache_miss = instance.nil?

      # On cache miss or forced reload, send API request
      instance = if !options[:reload] && instance
        instance
      else
        klazz.find(*related_request(klazz, resource, options, id))
      end

      # Cache the result
      if cache_miss
        # A new collection, because copies of the entry can share the old one
        collection = [*collection, instance].
          each_with_object(ModelCollection.new) { |model, copy| copy << model }
        keep_collection resource, options, collection
      end

      instance
    end

    # Returns the resources that were fetched before, but not to a caller with
    # other credentials. A caller without credentials gets what the entry keeps.
    def kept_collection(resource, options)
      kept = (@_kept || {})[resource.to_s]
      # The application can set resources when it creates the entry
      return self.instance_variable_get "@#{resource.to_s.pluralize}" unless kept

      credentials, collection = kept
      given = credentials_in options
      collection if given.none? || credentials == given.hash
    end

    # Keeps the credentials and the resources as one object that doesn't change,
    # because threads and copies of the entry can share it. The credentials are
    # only a number, because an application can store or print the entry.
    def keep_collection(resource, options, collection)
      given = credentials_in options
      kept = [given.any? ? given.hash : nil, collection].freeze

      @_kept = (@_kept || {}).merge(resource.to_s => kept)
    end

    # Returns the URL and the options for a request to a related resource
    def related_request(klazz, resource, options, id = nil)
      link = self.instance_variable_get "@#{resource}_url"

      # Without a link in the feed, use the configured URL
      url = link || url_from_configuration(klazz, options)

      # Without a source, the application created this entry and its URLs
      if @_source
        trusted = options[:trusted_origins] || @_trusted_origins ||
                  GreenButtonData.configuration.trusted_origins
        url = Origin.follow url, @_source, trusted, configured: !link

        # A trusted origin can link back to the origin of this entry
        trusted = [Origin.of(@_source), *trusted].uniq
        options = options.merge trusted_origins: trusted
      elsif id && link && link.to_s !~ /\A\w+:/
        # The application can use a link that is relative to the configured URL
        url = URI.join(url_from_configuration(klazz, options), link.to_s).to_s
        id = "#{id}/"
      end

      if id && link
        url = Origin.below "#{url}/", "#{url}/#{id}"
      elsif id
        url = Origin.join_id(url, id).to_s
      end

      return url, options
    end

    # The name doesn't end in "_url", because a link in a feed can define such names
    def url_from_configuration(klazz, options)
      klazz.send :url_path_prefix, klazz.send(:url_options, options)
    end
  end # Entry
end # GreenButtonData
