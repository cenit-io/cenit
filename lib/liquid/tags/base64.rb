
require 'base64'
require 'liquid/tags/cenit_basic_tag'

module Liquid
  class Base64 < CenitBasicTag
    tag :base64

    def initialize(tag_name, markup, tokens)
      super
      @value = Liquid::Expression.parse(markup.strip)
    end

    def render(context)
      ::Base64.strict_encode64(context.evaluate(@value).to_s)
    end
  end
end
