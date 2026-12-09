require "./luster/errors"
require "./luster/color_space"
require "./luster/target"
require "./luster/audit_issue"
require "./luster/image"
require "./luster/cubemap"
require "./luster/codec/codec"
require "./luster/texture_container"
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
  VERSION = "0.6.0"

  # Decodes raw image bytes into a linear-light `Luster::Image`.
  def self.decode(bytes : Bytes, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
    Codec.decode(bytes, color_space, format, filename)
  end

  # Decodes an `IO` stream into a linear-light `Luster::Image`.
  def self.decode(io : IO, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
    Codec.decode(io, color_space, format, filename)
  end

  # Decodes raw KTX2/DDS container bytes into a `Luster::TextureContainer` preserving all mips and faces.
  def self.decode_container(bytes : Bytes, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : TextureContainer
    Codec.decode_container(bytes, color_space, format, filename)
  end

  # Decodes a KTX2/DDS `IO` stream into a `Luster::TextureContainer` preserving all mips and faces.
  def self.decode_container(io : IO, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : TextureContainer
    Codec.decode_container(io, color_space, format, filename)
  end

  # Reads and decodes a KTX2/DDS container file from disk.
  def self.read_container(path : String, color_space : ColorSpace? = nil) : TextureContainer
    bytes = read_file_bytes(path, action: "read")
    Codec.decode_container(bytes, color_space, nil, path)
  end

  # Encodes a `Luster::Image` into raw image `Bytes`.
  def self.encode(image : Image, format : Format = Format::PNG, quality : Int32 = 90, bit_depth : Int32 = 8) : Bytes
    Codec.encode(image, format, quality, bit_depth)
  end

  # Encodes a `Luster::Image` directly to an `IO` stream.
  def self.encode(image : Image, io : IO, format : Format = Format::PNG, quality : Int32 = 90, bit_depth : Int32 = 8) : Nil
    Codec.encode(image, io, format, quality, bit_depth)
  end

  # Reads and decodes an image file from disk.
  def self.read(path : String, color_space : ColorSpace? = nil) : Image
    bytes = read_file_bytes(path, action: "read")
    Codec.decode(bytes, color_space, nil, path)
  end

  # Encodes and writes an image to disk, creating parent directories if needed.
  def self.write(path : String, image : Image, format : Format? = nil, quality : Int32 = 90, bit_depth : Int32 = 8) : Nil
    fmt = format || Format.from_extension(path)
    dir = File.dirname(path)
    Luster.mkdir_p(dir)
    File.open(path, "wb") do |file|
      Codec.encode(image, file, fmt, quality, bit_depth)
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Encodes a `[level][face]` mip/cubemap container directly to an `IO` stream as KTX2 or DDS.
  def self.encode_gpu_container(
    mip_levels : Array(Array(Image)),
    io : IO,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    Codec.encode_gpu_container(mip_levels, io, format, pixel_format, supercompression)
  end

  # Encodes a 2D mipmap chain into an `IO` stream as KTX2 or DDS.
  def self.encode_gpu_container(
    mips : Array(Image),
    io : IO,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    Codec.encode_gpu_container(mips.map { |lvl| [lvl] }, io, format, pixel_format, supercompression)
  end

  # Encodes a 6-face `Cubemap` into an `IO` stream as KTX2 or DDS.
  def self.encode_gpu_container(
    cubemap : Cubemap,
    io : IO,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    Codec.encode_gpu_container([cubemap.faces], io, format, pixel_format, supercompression)
  end

  # Encodes a `[level][face]` mip/cubemap container into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    mip_levels : Array(Array(Image)),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Bytes
    Codec.encode_gpu_container(mip_levels, format, pixel_format, supercompression)
  end

  # Encodes a 2D mipmap chain into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    mips : Array(Image),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Bytes
    Codec.encode_gpu_container(mips.map { |lvl| [lvl] }, format, pixel_format, supercompression)
  end

  # Encodes a 6-face `Cubemap` into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    cubemap : Cubemap,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Bytes
    Codec.encode_gpu_container([cubemap.faces], format, pixel_format, supercompression)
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
      Codec.encode_gpu_container(mip_levels, file, format: format, pixel_format: pixel_format, supercompression: supercompression)
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Encodes and writes a 2D mipmap chain to disk as KTX2 or DDS.
  def self.write_gpu_container(
    path : String,
    mips : Array(Image),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    write_gpu_container(path, mips.map { |lvl| [lvl] }, format, pixel_format, supercompression)
  end

  # Encodes and writes a 6-face `Cubemap` to disk as KTX2 or DDS.
  def self.write_gpu_container(
    path : String,
    cubemap : Cubemap,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    write_gpu_container(path, [cubemap.faces], format, pixel_format, supercompression)
  end

  # Inspects image metadata from raw bytes without decoding pixel buffers.
  def self.inspect(bytes : Bytes, filename : String? = nil, format : Format? = nil, file_size : Int64? = nil) : ImageInfo
    Codec.inspect(bytes, filename, format, file_size)
  end

  # Inspects image metadata from a file on disk without decoding pixel buffers.
  def self.inspect_file(path : String) : ImageInfo
    File.open(path, "rb") do |file|
      file_size = file.size
      prefix_len = Math.min(file_size, 65536_i64).to_i32
      prefix = prefix_len > 0 ? read_exact_bytes(file, prefix_len) : Bytes.empty
      begin
        Codec.inspect(prefix, path, file_size: file_size)
      rescue ex : FormatError
        raise ex if prefix.size.to_i64 >= file_size
        file.rewind
        full_bytes = read_file_stream(file, file_size, path)
        Codec.inspect(full_bytes, path, file_size: file_size)
      end
    end
  rescue ex : File::Error
    raise Error.new("Cannot inspect '#{path}': #{ex.message}")
  end

  # Reads a file directly into a sized `Bytes` buffer without intermediate `String` allocation.
  def self.read_file_bytes(path : String, action : String = "read") : Bytes
    File.open(path, "rb") do |file|
      read_file_stream(file, file.size, path)
    end
  rescue ex : File::Error
    raise Error.new("Cannot #{action} '#{path}': #{ex.message}")
  end

  private def self.read_file_stream(file : File, file_size : Int64, path : String) : Bytes
    raise FormatError.new("File '#{path}' exceeds maximum supported buffer size") if file_size > Int32::MAX.to_i64
    return file.getb_to_end if file_size <= 0_i64
    read_exact_bytes(file, file_size.to_i32)
  end

  private def self.read_exact_bytes(io : IO, length : Int32) : Bytes
    return Bytes.empty if length <= 0
    buf = Bytes.new(length)
    filled = 0
    while filled < length
      n = io.read(buf[filled..])
      break if n == 0
      filled += n
    end
    filled == length ? buf : buf[0, filled]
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
