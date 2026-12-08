module Luster
  # Unified decoded GPU texture container representation for KTX2 and DDS files.
  struct TextureContainer
    getter format : Format
    getter width : Int32
    getter height : Int32
    getter face_count : Int32
    getter level_count : Int32
    getter pixel_format : GPUPixelFormat
    getter mip_levels : Array(Array(Image))
    getter supercompression : Codec::KTX2::Supercompression?
    getter kvd : Hash(String, String)

    def initialize(
      @format : Format,
      @width : Int32,
      @height : Int32,
      @face_count : Int32,
      @level_count : Int32,
      @pixel_format : GPUPixelFormat,
      @mip_levels : Array(Array(Image)),
      @supercompression : Codec::KTX2::Supercompression? = nil,
      @kvd : Hash(String, String) = {} of String => String,
    )
    end

    def base_image : Image
      @mip_levels[0][0]
    end

    def cubemap? : Bool
      @face_count == 6
    end

    def cubemap(level : Int32 = 0) : Cubemap
      raise ValidationError.new("Container is not a 6-face cubemap (face_count=#{@face_count})") unless cubemap?
      raise ValidationError.new("Mip level #{level} out of bounds for #{@level_count} level(s)") if level < 0 || level >= @level_count
      Cubemap.new(@mip_levels[level])
    end

    def mip_chain(face : Int32 = 0) : Array(Image)
      raise ValidationError.new("Face index #{face} out of bounds for #{@face_count} face(s)") if face < 0 || face >= @face_count
      @mip_levels.map { |lvl| lvl[face] }
    end
  end
end
