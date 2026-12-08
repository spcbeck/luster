require "./luster/errors"
require "./luster/color_space"
require "./luster/target"
require "./luster/audit_issue"
require "./luster/image"
require "./luster/cubemap"
require "./luster/codec/codec"
require "./luster/transforms/bleed"
require "./luster/transforms/normal"
require "./luster/transforms/resize"
require "./luster/transforms/pack"
require "./luster/transforms/mips"
require "./luster/transforms/sky"
require "./luster/pbr/detector"
require "./luster/godot/material_emitter"
require "./luster/godot/import_auditor"
require "./luster/inspector"
require "./luster/checker"
require "./luster/pbr/set"
require "./luster/pbr/build_cache"
require "./luster/pbr/runner"
require "./luster/pbr/manifest"

# Pure-Crystal PBR & game texture pipeline library and CLI.
module Luster
  VERSION = "0.4.0"

  # Decodes raw image bytes into a linear-light `Luster::Image`.
  def self.decode(bytes : Bytes, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
    Codec.decode(bytes, color_space, format, filename)
  end

  # Decodes an `IO` stream into a linear-light `Luster::Image`.
  def self.decode(io : IO, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
    Codec.decode(io, color_space, format, filename)
  end

  # Encodes a `Luster::Image` into raw image `Bytes`.
  def self.encode(image : Image, format : Format = Format::PNG, quality : Int32 = 90) : Bytes
    Codec.encode(image, format, quality)
  end

  # Encodes a `Luster::Image` directly to an `IO` stream.
  def self.encode(image : Image, io : IO, format : Format = Format::PNG, quality : Int32 = 90) : Nil
    Codec.encode(image, io, format, quality)
  end

  # Reads and decodes an image file from disk.
  def self.read(path : String, color_space : ColorSpace? = nil) : Image
    bytes = File.read(path).to_slice
    Codec.decode(bytes, color_space, nil, path)
  rescue ex : File::Error
    raise Error.new("Cannot read '#{path}': #{ex.message}")
  end

  # Encodes and writes an image to disk, creating parent directories if needed.
  def self.write(path : String, image : Image, format : Format? = nil, quality : Int32 = 90) : Nil
    fmt = format || Format.from_extension(path)
    dir = File.dirname(path)
    Luster.mkdir_p(dir)
    File.open(path, "wb") do |file|
      Codec.encode(image, file, fmt, quality)
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Encodes and writes a `[level][face]` mip/cubemap container to disk as KTX2 or DDS.
  def self.write_gpu_container(
    path : String,
    mip_levels : Array(Array(Image)),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    raise ValidationError.new("Format '#{format.label}' is not a GPU container format (expected ktx2 or dds)") unless format.gpu_container?
    Luster.mkdir_p(File.dirname(path))
    File.open(path, "wb") do |file|
      case format
      when .ktx2?
        Codec::KTX2.encode(mip_levels, file, pixel_format: pixel_format, supercompression: supercompression)
      when .dds?
        Codec::DDS.encode(mip_levels, file, pixel_format: pixel_format)
      else
        raise ValidationError.new("Format '#{format.label}' is not a GPU container format")
      end
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Inspects image metadata from raw bytes without decoding pixel buffers.
  def self.inspect(bytes : Bytes, filename : String? = nil, format : Format? = nil) : ImageInfo
    Codec.inspect(bytes, filename, format)
  end

  # Inspects image metadata from a file on disk without decoding pixel buffers.
  def self.inspect_file(path : String) : ImageInfo
    bytes = File.read(path).to_slice
    Codec.inspect(bytes, path)
  rescue ex : File::Error
    raise Error.new("Cannot inspect '#{path}': #{ex.message}")
  end

  # Concurrency-safe equivalent of `Dir.mkdir_p` for multi-threaded (`-Dexecution_context`) runs.
  # Tolerates `File::AlreadyExistsError` races on intermediate and leaf directories while still
  # raising if an existing path component is not a directory.
  def self.mkdir_p(path : String) : Nil
    return if path.empty? || path == "." || Dir.exists?(path)

    normalized = Path.new(path).normalize
    normalized.each_parent do |parent|
      next if Dir.exists?(parent)
      begin
        Dir.mkdir(parent)
      rescue ex : File::AlreadyExistsError
        raise ex unless Dir.exists?(parent)
      end
    end

    return if Dir.exists?(normalized)
    begin
      Dir.mkdir(normalized)
    rescue ex : File::AlreadyExistsError
      raise ex unless Dir.exists?(normalized)
    end
  end
end
