module CrImage::PNG
  class Reader
    def self.read(io : IO, decompression_config : DecompressionGuard::Config?) : CrImage::Image
      new(io, decompression_config).parse
    end
  end
end

CrImage::DecompressionGuard.default_config = Luster::DecodeLimits.new.to_crimage_guard_config
