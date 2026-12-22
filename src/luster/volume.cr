module Luster
  # Three-dimensional volumetric texture stored as an ordered array of Z-slices.
  class Volume
    getter slices : Array(Image)
    getter width : Int32
    getter height : Int32
    getter depth : Int32

    def initialize(@slices : Array(Image))
      raise ValidationError.new("Volume must have at least 1 slice") if @slices.empty?
      w = @slices[0].width
      h = @slices[0].height
      raise ValidationError.new("Volume dimensions must be positive (got #{w}x#{h})") if w <= 0 || h <= 0

      @slices.each_with_index do |slice, z|
        unless slice.width == w && slice.height == h
          raise ValidationError.new("Volume slice #{z} dimensions #{slice.width}x#{slice.height} must match #{w}x#{h}")
        end
      end

      @width = w
      @height = h
      @depth = @slices.size
    end

    def color_space : ColorSpace
      @slices[0].color_space
    end

    def color_space=(cs : ColorSpace) : ColorSpace
      @slices.each(&.color_space=(cs))
      cs
    end

    def [](z : Int32) : Image
      @slices[z]
    end

    # Splits a tiled 2D slice sheet (`cols x rows` cells, row-major) into a `Volume`.
    # When `depth` is omitted, extracts all `cols * rows` slices.
    def self.from_slice_sheet(image : Image, cols : Int32, rows : Int32, depth : Int32? = nil) : Volume
      raise ValidationError.new("Slice sheet cols and rows must be positive (got #{cols}x#{rows})") if cols <= 0 || rows <= 0
      if image.width % cols != 0 || image.height % rows != 0
        raise ValidationError.new("Image dimensions #{image.width}x#{image.height} are not evenly divisible by slice grid #{cols}x#{rows}")
      end

      max_slices = cols.to_i64 * rows.to_i64
      resolved_depth = depth || max_slices.to_i32
      if resolved_depth <= 0 || resolved_depth.to_i64 > max_slices
        raise ValidationError.new("Volume depth #{resolved_depth} must be in 1..#{max_slices} for slice grid #{cols}x#{rows}")
      end

      slice_w = image.width // cols
      slice_h = image.height // rows
      src = image.pixels
      src_w = image.width
      row_len = slice_w * 4
      cs = image.color_space

      slices = Array(Image).new(resolved_depth) do |z|
        col = z % cols
        row = z // cols
        sx = col * slice_w
        sy = row * slice_h
        slice_img = Image.new(slice_w, slice_h, cs)
        dst = slice_img.pixels
        slice_h.times do |y|
          src_off = ((sy + y) * src_w + sx) * 4
          src[src_off, row_len].copy_to(dst[y * row_len, row_len])
        end
        slice_img
      end

      new(slices)
    end

    # Packs this volume's Z-slices into a tiled 2D slice sheet (`cols x rows` cells, row-major).
    def to_slice_sheet(cols : Int32, rows : Int32) : Image
      raise ValidationError.new("Slice sheet cols and rows must be positive (got #{cols}x#{rows})") if cols <= 0 || rows <= 0
      capacity = cols.to_i64 * rows.to_i64
      if capacity < @depth.to_i64
        raise ValidationError.new("Slice grid #{cols}x#{rows} (capacity #{capacity}) is too small for volume depth #{@depth}")
      end

      sheet_w = cols * @width
      sheet_h = rows * @height
      sheet = Image.new(sheet_w, sheet_h, color_space)
      dst = sheet.pixels
      row_len = @width * 4

      @slices.each_with_index do |slice, z|
        col = z % cols
        row = z // cols
        dx = col * @width
        dy = row * @height
        src = slice.pixels
        @height.times do |y|
          dst_off = ((dy + y) * sheet_w + dx) * 4
          src[y * row_len, row_len].copy_to(dst[dst_off, row_len])
        end
      end

      sheet
    end
  end
end
