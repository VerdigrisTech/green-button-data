require 'sax-machine/handlers/sax_nokogiri_handler'

module GreenButtonData
  module Parser
    ##
    # Parses XML without loading external entities or external DTDs.
    #
    # The Nokogiri handler in sax-machine sets +replace_entities+ to true. With
    # that setting, a document can read local files and send requests from the
    # host. This module replaces that handler for the parser classes of this gem
    # only, so other users of sax-machine in the same process are not affected.
    # It applies to the class that +parse+ is called on, so a sax-machine class of
    # your own that contains one of these classes still uses the original handler.
    #
    # Entities that a document defines for itself are not expanded in attributes.
    module SafeParsing
      class Handler < SAXMachine::SAXNokogiriHandler
        # Values up to this size are converted directly and never remembered, so
        # that a document with many short attributes does not use extra memory.
        MAX_DIRECT_BYTES = 128

        def sax_parse(xml_input)
          parser = Nokogiri::XML::SAX::Parser.new(self)
          parser.parse(xml_input) { |ctx| ctx.replace_entities = false }
        end

        # With +replace_entities+ off, libxml2 reports "&amp;" in an attribute
        # as "&#38;". Restore it so that links keep their query strings.
        def start_element(name, attrs = [])
          restored = attrs.map do |key, value|
            [key, restore_ampersands(name, key, value)]
          end

          super(name, restored)
        end

        private

        # A document type declaration can give every element the same long default
        # attribute. Remember the last long value for each element, attribute, and
        # length, so that a short document cannot cause many long conversions.
        def restore_ampersands(element, attribute, value)
          return value unless value && value.include?('&#38;')
          return value.gsub('&#38;', '&') if value.bytesize <= MAX_DIRECT_BYTES

          @restored_values ||= {}
          cache_key = [element, attribute, value.bytesize]
          original, restored = @restored_values[cache_key]

          unless original == value
            restored = value.gsub('&#38;', '&')
            @restored_values[cache_key] = [value, restored]
          end

          restored.dup
        end
      end

      def parse(xml_input, on_error = nil, on_warning = nil)
        return super unless SAXMachine.handler.to_sym == :nokogiri

        Handler.new(self, on_error, on_warning).sax_parse(xml_input)
        self
      end
    end

    constants.map { |name| const_get(name) }.grep(Class).each do |parser_class|
      parser_class.send(:include, SafeParsing)
    end
  end
end
