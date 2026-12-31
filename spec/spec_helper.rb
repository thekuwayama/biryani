require 'biryani'

# rubocop: disable Style/MixinUsage
include Biryani
# rubocop: enable Style/MixinUsage

def do_nothing_spawner
  Ractor.make_shareable(Stream::Spawner.new(Ractor.shareable_proc { |_, _| }))
end

def pseudo_fields(hash)
  hash.each_with_object(HTTP::PseudoFields.new) { |(name, value), acc| acc.public_send("#{name}=", value) }
end
