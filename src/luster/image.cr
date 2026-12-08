module Luster
  # Linear-light RGBA `Float32` image buffer with explicit color-space metadata.
  #
  # Pixel data is stored as interleaved RGBA `Float32` (`width * height * 4` elements).
  class Image
    getter width : Int32
    getter height : Int32
    property color_space : ColorSpace
    getter pixels : Slice(Float32)

    def initialize(@width : Int32, @height : Int32, @color_space : ColorSpace = ColorSpace::SRGB, pixels : Slice(Float32)? = nil)
      raise ValidationError.new("Image width and height must be positive (got #{@width}x#{@height})") if @width <= 0 || @height <= 0
      expected = @width.to_i64 * @height.to_i64 * 4_i64
      if expected > Int32::MAX
        raise ValidationError.new("Image dimensions #{@width}x#{@height} exceed maximum buffer size")
      end
      if buf = pixels
        raise ValidationError.new("Pixel buffer length #{buf.size} does not match expected #{expected}") unless buf.size.to_i64 == expected
        @pixels = buf
      else
        @pixels = Slice(Float32).new(expected.to_i32, 0.0_f32)
      end
    end

    # Creates an image filled with a uniform linear RGBA color.
    def self.solid(width : Int32, height : Int32, r : Float32, g : Float32, b : Float32, a : Float32 = 1.0_f32, color_space : ColorSpace = ColorSpace::SRGB) : Image
      img = new(width, height, color_space)
      pix = img.pixels
      total = width * height
      i = 0
      while i < total
        idx = i * 4
        pix[idx] = r
        pix[idx + 1] = g
        pix[idx + 2] = b
        pix[idx + 3] = a
        i += 1
      end
      img
    end

    # Returns the linear RGBA tuple at `(x, y)`.
    def pixel(x : Int32, y : Int32) : {Float32, Float32, Float32, Float32}
      if x < 0 || x >= @width || y < 0 || y >= @height
        raise IndexError.new("Pixel coordinates (#{x}, #{y}) out of bounds for #{@width}x#{@height}")
      end
      idx = (y * @width + x) * 4
      {@pixels[idx], @pixels[idx + 1], @pixels[idx + 2], @pixels[idx + 3]}
    end

    # Sets the linear RGBA values at `(x, y)`.
    def set_pixel(x : Int32, y : Int32, r : Float32, g : Float32, b : Float32, a : Float32) : Nil
      if x < 0 || x >= @width || y < 0 || y >= @height
        raise IndexError.new("Pixel coordinates (#{x}, #{y}) out of bounds for #{@width}x#{@height}")
      end
      idx = (y * @width + x) * 4
      @pixels[idx] = r
      @pixels[idx + 1] = g
      @pixels[idx + 2] = b
      @pixels[idx + 3] = a
    end

    # Samples `(x, y)` clamping coordinates to image bounds.
    def sample_clamped(x : Int32, y : Int32) : {Float32, Float32, Float32, Float32}
      cx = x.clamp(0, @width - 1)
      cy = y.clamp(0, @height - 1)
      idx = (cy * @width + cx) * 4
      {@pixels[idx], @pixels[idx + 1], @pixels[idx + 2], @pixels[idx + 3]}
    end

    # Samples `(x, y)` wrapping coordinates modulo image dimensions (for seamless tiling).
    def sample_wrapped(x : Int32, y : Int32) : {Float32, Float32, Float32, Float32}
      wx = x % @width
      wy = y % @height
      idx = (wy * @width + wx) * 4
      {@pixels[idx], @pixels[idx + 1], @pixels[idx + 2], @pixels[idx + 3]}
    end

    # Returns a deep copy of this image.
    def clone : Image
      copy = Slice(Float32).new(@pixels.size, 0.0_f32)
      @pixels.copy_to(copy)
      Image.new(@width, @height, @color_space, copy)
    end

    # Returns true if any pixel has alpha strictly less than 1.0 (within 8-bit epsilon).
    def has_transparency? : Bool
      total = @width * @height
      i = 0
      while i < total
        return true if @pixels[i * 4 + 3] < (254.5_f32 / 255.0_f32)
        i += 1
      end
      false
    end

    # Returns true if both width and height are powers of two.
    def power_of_two? : Bool
      self.class.power_of_two?(@width) && self.class.power_of_two?(@height)
    end

    # Checks if an integer is a positive power of two.
    def self.power_of_two?(value : Int32) : Bool
      value > 0 && (value & (value - 1)) == 0
    end
  end
end
