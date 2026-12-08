module Luster
  # Six-face square cubemap in standard right-handed OpenGL/KTX2/DDS face order:
  # `0: +X (px)`, `1: -X (nx)`, `2: +Y (py)`, `3: -Y (ny)`, `4: +Z (pz)`, `5: -Z (nz)`.
  class Cubemap
    FACE_NAMES = ["px", "nx", "py", "ny", "pz", "nz"]

    getter faces : Array(Image)
    getter face_size : Int32

    def initialize(@faces : Array(Image))
      raise ValidationError.new("Cubemap must have exactly 6 faces (got #{@faces.size})") unless @faces.size == 6
      size = @faces[0].width
      raise ValidationError.new("Cubemap face size must be positive (got #{size})") if size <= 0
      @faces.each_with_index do |face, idx|
        unless face.width == size && face.height == size
          raise ValidationError.new("Cubemap face #{FACE_NAMES[idx]} dimensions #{face.width}x#{face.height} must be square #{size}x#{size}")
        end
      end
      @face_size = size
    end

    def color_space : ColorSpace
      @faces[0].color_space
    end

    def color_space=(cs : ColorSpace) : ColorSpace
      @faces.each(&.color_space=(cs))
      cs
    end

    def [](index : Int32) : Image
      @faces[index]
    end
  end
end
