require 'liquid/drop'

module Cenit
  module Liquidfier
    def to_liquid
      @cenit_liquid_drop ||= Cenit::Liquidfier::Drop.new(self)
    end

    class Drop < Liquid::Drop

      def initialize(object)
        @object = object
      end

      def invoke_drop(method_or_key)
        key = method_or_key.to_s
        fields = @object.default_hash(protected: true, include_id: true, plain_properties: true)
        fields.is_a?(Hash) && fields.key?(key) ? fields[key] : liquid_method_missing(key)
      end

      def [](method_or_key)
        invoke_drop(method_or_key)
      end

    end
  end
end
