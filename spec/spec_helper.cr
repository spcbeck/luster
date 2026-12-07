require "spec"
require "file_utils"
require "../src/luster"
require "../src/luster/cli"

module SpecFixtures
  # Creates a temporary directory for the duration of the block and cleans it up afterwards.
  def self.with_temp_dir(&block : String ->) : Nil
    dir = File.tempname("luster_spec_")
    Dir.mkdir_p(dir)
    begin
      yield dir
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  # Generates an alternating 0.0 / 1.0 checkerboard image.
  def self.checkerboard(width : Int32, height : Int32, cell_size : Int32 = 1, color_space : Luster::ColorSpace = Luster::ColorSpace::SRGB) : Luster::Image
    img = Luster::Image.new(width, height, color_space)
    height.times do |y|
      width.times do |x|
        white = ((x // cell_size) + (y // cell_size)).even?
        v = white ? 1.0_f32 : 0.0_f32
        img.set_pixel(x, y, v, v, v, 1.0_f32)
      end
    end
    img
  end

  # Generates a horizontal or vertical linear grayscale ramp `[0, 1]`.
  def self.height_ramp(width : Int32, height : Int32, vertical : Bool = false) : Luster::Image
    img = Luster::Image.new(width, height, Luster::ColorSpace::Linear)
    height.times do |y|
      width.times do |x|
        v = if vertical
              height > 1 ? y.to_f32 / (height - 1).to_f32 : 0.0_f32
            else
              width > 1 ? x.to_f32 / (width - 1).to_f32 : 0.0_f32
            end
        img.set_pixel(x, y, v, v, v, 1.0_f32)
      end
    end
    img
  end

  # Generates a tileable periodic height field for wrap-mode testing.
  def self.periodic_height(size : Int32) : Luster::Image
    img = Luster::Image.new(size, size, Luster::ColorSpace::Linear)
    size.times do |y|
      size.times do |x|
        u = x.to_f64 / size.to_f64
        v = y.to_f64 / size.to_f64
        h = 0.5 + 0.25 * Math.sin(2.0 * Math::PI * u) + 0.25 * Math.cos(2.0 * Math::PI * v)
        f = h.to_f32
        img.set_pixel(x, y, f, f, f, 1.0_f32)
      end
    end
    img
  end

  # Generates an alpha cutout with a colored opaque center block surrounded by transparent black `(0, 0, 0, 0)`.
  def self.alpha_cutout(width : Int32, height : Int32, r : Float32 = 1.0_f32, g : Float32 = 0.25_f32, b : Float32 = 0.1_f32) : Luster::Image
    img = Luster::Image.new(width, height, Luster::ColorSpace::SRGB)
    x0 = width // 4
    x1 = width - x0
    y0 = height // 4
    y1 = height - y0
    height.times do |y|
      width.times do |x|
        if x >= x0 && x < x1 && y >= y0 && y < y1
          img.set_pixel(x, y, r, g, b, 1.0_f32)
        else
          img.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
        end
      end
    end
    img
  end

  # Generates a uniform tilted normal field packed into `[0, 1]`.
  def self.normal_field(width : Int32, height : Int32, nx : Float32, ny : Float32, nz : Float32, normalize : Bool = true) : Luster::Image
    vx, vy, vz = nx, ny, nz
    if normalize
      len = Math.sqrt(vx * vx + vy * vy + vz * vz)
      vx /= len
      vy /= len
      vz /= len
    end
    Luster::Image.solid(
      width,
      height,
      vx * 0.5_f32 + 0.5_f32,
      vy * 0.5_f32 + 0.5_f32,
      vz * 0.5_f32 + 0.5_f32,
      1.0_f32,
      Luster::ColorSpace::Linear
    )
  end
end
