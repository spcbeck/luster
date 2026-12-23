require "random/secure"
require "./luster/errors"
require "./luster/parallel"
require "./luster/simd"
require "./luster/color_space"
require "./luster/color_metadata"
require "./luster/target"
require "./luster/glob"
require "./luster/audit_issue"
require "./luster/image"
require "./luster/cubemap"
require "./luster/volume"
require "./luster/codec/codec"
require "./luster/texture_container"
require "./luster/transforms/bleed"
require "./luster/transforms/normal"
require "./luster/transforms/resize"
require "./luster/transforms/pack"
require "./luster/transforms/unpack"
require "./luster/transforms/geometry"
require "./luster/transforms/mips"
require "./luster/transforms/sky"
require "./luster/pbr/detector"
require "./luster/pbr/semantic_linter"
require "./luster/godot/material_emitter"
require "./luster/godot/import_auditor"
require "./luster/inspector"
require "./luster/checker"
require "./luster/pbr/set"
require "./luster/pbr/build_cache"
require "./luster/pbr/manifest"
require "./luster/pbr/runner"

# Pure-Crystal PBR & game texture pipeline library and CLI.
module Luster
  VERSION = "0.14.0"

  # Returns the active decode dimension/memory safety limits.
  def self.decode_limits : DecodeLimits
    Codec.decode_limits
  end

  # Sets the active decode dimension/memory safety limits.
  def self.decode_limits=(limits : DecodeLimits) : DecodeLimits
    Codec.decode_limits = limits
  end

  # Temporarily overrides decode limits for the duration of the block.
  def self.with_decode_limits(limits : DecodeLimits, &)
    Codec.with_decode_limits(limits) do
      yield
    end
  end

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
  def self.encode(
    image : Image,
    format : Format = Format::PNG,
    quality : Int32 = 90,
    bit_depth : Int32 = 8,
    lossless : Bool? = nil,
    png_compression : PngCompression = PngCompression::Default,
    png_color_metadata : PngColorMetadata? = nil,
  ) : Bytes
    Codec.encode(image, format, quality, bit_depth, lossless, png_compression, png_color_metadata)
  end

  # Encodes a `Luster::Image` directly to an `IO` stream.
  def self.encode(
    image : Image,
    io : IO,
    format : Format = Format::PNG,
    quality : Int32 = 90,
    bit_depth : Int32 = 8,
    lossless : Bool? = nil,
    png_compression : PngCompression = PngCompression::Default,
    png_color_metadata : PngColorMetadata? = nil,
  ) : Nil
    Codec.encode(image, io, format, quality, bit_depth, lossless, png_compression, png_color_metadata)
  end

  # Reads and decodes an image file from disk.
  def self.read(path : String, color_space : ColorSpace? = nil) : Image
    bytes = read_file_bytes(path, action: "read")
    Codec.decode(bytes, color_space, nil, path)
  end

  # Atomically writes to `path` via a temporary file in the same directory and `File.rename`.
  def self.atomic_write(path : String, & : File ->) : Nil
    dir = File.dirname(path)
    Luster.mkdir_p(dir)
    tmp_path = File.join(dir, ".#{File.basename(path)}.luster_tmp_#{Process.pid}_#{Random::Secure.hex(6)}")
    begin
      File.open(tmp_path, "wb") do |file|
        yield file
        file.flush
      end
      File.rename(tmp_path, path)
    rescue ex
      File.delete?(tmp_path)
      if ex.is_a?(File::Error)
        raise Error.new("Cannot write '#{path}': #{ex.message}")
      end
      raise ex
    end
  end

  # Encodes and writes an image to disk, creating parent directories if needed.
  def self.write(
    path : String,
    image : Image,
    format : Format? = nil,
    quality : Int32 = 90,
    bit_depth : Int32 = 8,
    lossless : Bool? = nil,
    atomic : Bool = false,
    png_compression : PngCompression = PngCompression::Default,
    png_color_metadata : PngColorMetadata? = nil,
  ) : Nil
    fmt = format || Format.from_extension(path)
    if atomic
      atomic_write(path) do |file|
        Codec.encode(image, file, fmt, quality, bit_depth, lossless, png_compression, png_color_metadata)
      end
    else
      dir = File.dirname(path)
      Luster.mkdir_p(dir)
      File.open(path, "wb") do |file|
        Codec.encode(image, file, fmt, quality, bit_depth, lossless, png_compression, png_color_metadata)
      end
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
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    Codec.encode_gpu_container(mip_levels, io, format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a 2D mipmap chain into an `IO` stream as KTX2 or DDS.
  def self.encode_gpu_container(
    mips : Array(Image),
    io : IO,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    Codec.encode_gpu_container(mips.map { |lvl| [lvl] }, io, format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a 6-face `Cubemap` into an `IO` stream as KTX2 or DDS.
  def self.encode_gpu_container(
    cubemap : Cubemap,
    io : IO,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    Codec.encode_gpu_container([cubemap.faces], io, format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a `[level][face]` mip/cubemap container into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    mip_levels : Array(Array(Image)),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Bytes
    Codec.encode_gpu_container(mip_levels, format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a 2D mipmap chain into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    mips : Array(Image),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Bytes
    Codec.encode_gpu_container(mips.map { |lvl| [lvl] }, format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a 6-face `Cubemap` into raw `Bytes` as KTX2 or DDS.
  def self.encode_gpu_container(
    cubemap : Cubemap,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Bytes
    Codec.encode_gpu_container([cubemap.faces], format, pixel_format, supercompression, quality: quality, target: target)
  end

  # Encodes a 3D `Volume` into an `IO` stream as KTX2.
  def self.encode_gpu_container(
    volume : Volume,
    io : IO,
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    Codec.encode_gpu_container([volume], io, format, pixel_format, supercompression)
  end

  # Encodes a 3D mipmap chain of `Volume` levels into an `IO` stream as KTX2.
  def self.encode_gpu_container(
    volumes : Array(Volume),
    io : IO,
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Nil
    Codec.encode_gpu_container(volumes, io, format, pixel_format, supercompression)
  end

  # Encodes a 3D `Volume` into raw `Bytes` as KTX2.
  def self.encode_gpu_container(
    volume : Volume,
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Bytes
    Codec.encode_gpu_container([volume], format, pixel_format, supercompression)
  end

  # Encodes a 3D mipmap chain of `Volume` levels into raw `Bytes` as KTX2.
  def self.encode_gpu_container(
    volumes : Array(Volume),
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
  ) : Bytes
    Codec.encode_gpu_container(volumes, format, pixel_format, supercompression)
  end

  # Encodes and writes a `[level][face]` mip/cubemap container to disk as KTX2 or DDS.
  def self.write_gpu_container(
    path : String,
    mip_levels : Array(Array(Image)),
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    atomic : Bool = false,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    raise ValidationError.new("Format '#{format.label}' is not a GPU container format (expected ktx2 or dds)") unless format.gpu_container?
    if atomic
      atomic_write(path) do |file|
        Codec.encode_gpu_container(mip_levels, file, format: format, pixel_format: pixel_format, supercompression: supercompression, quality: quality, target: target)
      end
    else
      Luster.mkdir_p(File.dirname(path))
      File.open(path, "wb") do |file|
        Codec.encode_gpu_container(mip_levels, file, format: format, pixel_format: pixel_format, supercompression: supercompression, quality: quality, target: target)
      end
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
    atomic : Bool = false,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    write_gpu_container(path, mips.map { |lvl| [lvl] }, format, pixel_format, supercompression, atomic: atomic, quality: quality, target: target)
  end

  # Encodes and writes a 6-face `Cubemap` to disk as KTX2 or DDS.
  def self.write_gpu_container(
    path : String,
    cubemap : Cubemap,
    format : Format,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    atomic : Bool = false,
    quality : Int32 = 90,
    target : Target? = nil,
  ) : Nil
    write_gpu_container(path, [cubemap.faces], format, pixel_format, supercompression, atomic: atomic, quality: quality, target: target)
  end

  # Encodes and writes a 3D mipmap chain of `Volume` levels to disk as KTX2.
  def self.write_gpu_container(
    path : String,
    volumes : Array(Volume),
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    atomic : Bool = false,
  ) : Nil
    raise ValidationError.new("3D volume encoding is only supported for KTX2 containers (got #{format.label})") unless format.ktx2?
    if atomic
      atomic_write(path) do |file|
        Codec.encode_gpu_container(volumes, file, format: format, pixel_format: pixel_format, supercompression: supercompression)
      end
    else
      Luster.mkdir_p(File.dirname(path))
      File.open(path, "wb") do |file|
        Codec.encode_gpu_container(volumes, file, format: format, pixel_format: pixel_format, supercompression: supercompression)
      end
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Encodes and writes a single 3D `Volume` to disk as KTX2.
  def self.write_gpu_container(
    path : String,
    volume : Volume,
    format : Format = Format::KTX2,
    pixel_format : GPUPixelFormat? = nil,
    supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
    atomic : Bool = false,
  ) : Nil
    write_gpu_container(path, [volume], format, pixel_format, supercompression, atomic: atomic)
  end

  # Encodes and writes a BasisU-compressed KTX2 texture (`UASTC` or `ETC1S`) to disk.
  def self.write_basisu_ktx2(
    path : String,
    image : Image,
    mode : Ktx2Mode = Ktx2Mode::Auto,
    is_data : Bool = false,
    is_normal : Bool = false,
    quality : Int32 = 85,
    gen_mips : Bool = true,
    max_levels : Int32? = nil,
    atomic : Bool = false,
    rdo : Bool = true,
  ) : Nil
    if atomic
      atomic_write(path) do |file|
        Codec::BasisU.encode_ktx2(
          image,
          file,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          gen_mips: gen_mips,
          max_levels: max_levels,
          rdo: rdo
        )
      end
    else
      Luster.mkdir_p(File.dirname(path))
      File.open(path, "wb") do |file|
        Codec::BasisU.encode_ktx2(
          image,
          file,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          gen_mips: gen_mips,
          max_levels: max_levels,
          rdo: rdo
        )
      end
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
  end

  # Encodes and writes a BasisU-compressed KTX2 texture with pre-baked mip levels to disk.
  def self.write_basisu_ktx2(
    path : String,
    mips : Array(Image),
    mode : Ktx2Mode = Ktx2Mode::Auto,
    is_data : Bool = false,
    is_normal : Bool = false,
    quality : Int32 = 85,
    atomic : Bool = false,
    rdo : Bool = true,
  ) : Nil
    if atomic
      atomic_write(path) do |file|
        Codec::BasisU.encode_ktx2(
          mips,
          file,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          rdo: rdo
        )
      end
    else
      Luster.mkdir_p(File.dirname(path))
      File.open(path, "wb") do |file|
        Codec::BasisU.encode_ktx2(
          mips,
          file,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          rdo: rdo
        )
      end
    end
  rescue ex : File::Error
    raise Error.new("Cannot write '#{path}': #{ex.message}")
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

  # Concurrency-safe equivalent of `Dir.mkdir_p` for multi-threaded execution runs.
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
