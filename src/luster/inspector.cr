require "json"

module Luster
  # GPU VRAM compression target used for budget estimation and checks.
  enum VramFormat
    RGBA8
    BC7
    ETC2
    ASTC

    def self.parse(str : String) : VramFormat
      case str.strip.downcase
      when "rgba8"            then RGBA8
      when "bc7", "bptc"      then BC7
      when "etc2"             then ETC2
      when "astc", "astc_4x4" then ASTC
      else
        raise ValidationError.new("Unsupported VRAM format '#{str}' (expected rgba8, bc7, etc2, or astc)")
      end
    end

    def label : String
      case self
      in RGBA8 then "rgba8"
      in BC7   then "bc7"
      in ETC2  then "etc2"
      in ASTC  then "astc"
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.string(label)
    end

    def self.new(pull : JSON::PullParser) : self
      parse(pull.read_string)
    end
  end

  # Estimated GPU VRAM footprints (base + full mipmap chain).
  struct VramEstimate
    include JSON::Serializable

    getter rgba8_bytes : Int64
    getter rgba8_mipmapped_bytes : Int64
    getter bc7_bytes : Int64
    getter etc2_bytes : Int64
    getter astc_4x4_bytes : Int64

    def initialize(
      @rgba8_bytes : Int64,
      @rgba8_mipmapped_bytes : Int64,
      @bc7_bytes : Int64,
      @etc2_bytes : Int64,
      @astc_4x4_bytes : Int64,
    )
    end

    def self.from_image_info(info : ImageInfo) : VramEstimate
      eff_mips = info.format.gpu_container? ? info.mip_levels : nil
      gpu_fmt = info.gpu_format
      eff_depth = (info.format.hdr? || gpu_fmt.try { |fmt| fmt.ends_with?("FLOAT") || fmt.includes?("HDR") }) ? info.bit_depth : 8
      block_w, block_h = astc_block_dims(gpu_fmt)
      from_dimensions(
        info.width,
        info.height,
        info.has_alpha?,
        info.face_count,
        mip_levels: eff_mips,
        bit_depth: eff_depth,
        block_w: block_w,
        block_h: block_h,
        depth: info.depth
      )
    end

    private def self.astc_block_dims(gpu_format : String?) : {Int32, Int32}
      return {4, 4} unless fmt = gpu_format
      return {6, 6} if fmt == "BASIS_UASTC_HDR_6X6I"
      if md = fmt.match(/BASIS_XUASTC_LDR_(\d+)X(\d+)/)
        return {md[1].to_i32, md[2].to_i32}
      end
      {4, 4}
    end

    def self.from_dimensions(
      width : Int32,
      height : Int32,
      has_alpha : Bool,
      face_count : Int32 = 1,
      mip_levels : Int32? = nil,
      bit_depth : Int32 = 8,
      block_w : Int32 = 4,
      block_h : Int32 = 4,
      depth : Int32 = 1,
    ) : VramEstimate
      faces = Math.max(1, face_count).to_i64
      eff_depth = Math.max(1, depth)
      uncompressed_bpp = bit_depth >= 32 ? 16_i64 : (bit_depth >= 16 ? 8_i64 : 4_i64)
      base_rgba8 = width.to_i64 * height.to_i64 * eff_depth.to_i64 * uncompressed_bpp * faces
      mip_rgba8 = 0_i64
      bc7 = 0_i64
      etc2 = 0_i64
      astc = 0_i64

      mw = width
      mh = height
      md = eff_depth
      etc2_block_bytes = has_alpha ? 16_i64 : 8_i64
      bw = Math.max(1, block_w)
      bh = Math.max(1, block_h)
      max_mips = mip_levels.try { |lvl| Math.max(1, lvl) }
      level_idx = 0

      loop do
        md_i64 = md.to_i64
        mip_rgba8 += mw.to_i64 * mh.to_i64 * md_i64 * uncompressed_bpp * faces
        blocks_x = ((mw + 3) // 4).to_i64
        blocks_y = ((mh + 3) // 4).to_i64
        blocks = blocks_x * blocks_y * md_i64 * faces
        astc_blocks = ((mw + bw - 1) // bw).to_i64 * ((mh + bh - 1) // bh).to_i64 * md_i64 * faces
        bc7 += blocks * 16_i64
        etc2 += blocks * etc2_block_bytes
        astc += astc_blocks * 16_i64

        level_idx += 1
        break if max_mips && level_idx >= max_mips
        break if mw == 1 && mh == 1 && md == 1
        mw = Math.max(1, mw // 2)
        mh = Math.max(1, mh // 2)
        md = Math.max(1, md // 2)
      end

      new(
        rgba8_bytes: base_rgba8,
        rgba8_mipmapped_bytes: mip_rgba8,
        bc7_bytes: bc7,
        etc2_bytes: etc2,
        astc_4x4_bytes: astc
      )
    end

    def bytes_for(format : VramFormat) : Int64
      case format
      in VramFormat::RGBA8 then @rgba8_mipmapped_bytes
      in VramFormat::BC7   then @bc7_bytes
      in VramFormat::ETC2  then @etc2_bytes
      in VramFormat::ASTC  then @astc_4x4_bytes
      end
    end

    def +(other : VramEstimate) : VramEstimate
      VramEstimate.new(
        rgba8_bytes: @rgba8_bytes + other.rgba8_bytes,
        rgba8_mipmapped_bytes: @rgba8_mipmapped_bytes + other.rgba8_mipmapped_bytes,
        bc7_bytes: @bc7_bytes + other.bc7_bytes,
        etc2_bytes: @etc2_bytes + other.etc2_bytes,
        astc_4x4_bytes: @astc_4x4_bytes + other.astc_4x4_bytes
      )
    end

    def self.zero : VramEstimate
      new(0_i64, 0_i64, 0_i64, 0_i64, 0_i64)
    end
  end

  module Inspector
    struct Entry
      include JSON::Serializable

      getter path : String
      getter format : Format
      getter width : Int32
      getter height : Int32
      getter depth : Int32
      getter channels : Int32
      getter bit_depth : Int32
      getter? has_alpha : Bool
      getter? power_of_two : Bool
      getter? lossless : Bool
      getter file_size : Int64
      getter mip_levels : Int32
      getter face_count : Int32
      getter gpu_format : String?
      getter supercompression : String?
      getter vram : VramEstimate
      getter role : String
      @[JSON::Field(emit_null: false)]
      getter cicp : Cicp?
      @[JSON::Field(emit_null: false)]
      getter mdcv : Mdcv?
      @[JSON::Field(emit_null: false)]
      getter clli : Clli?

      def initialize(info : ImageInfo, @vram : VramEstimate, @role : String = "unknown")
        @path = info.path || ""
        @format = info.format
        @width = info.width
        @height = info.height
        @depth = info.depth
        @channels = info.channels
        @bit_depth = info.bit_depth
        @has_alpha = info.has_alpha?
        @power_of_two = info.power_of_two?
        @lossless = info.lossless?
        @file_size = info.file_size
        @mip_levels = info.mip_levels
        @face_count = info.face_count
        @gpu_format = info.gpu_format
        @supercompression = info.supercompression
        @cicp = info.cicp
        @mdcv = info.mdcv
        @clli = info.clli
      end
    end

    struct Report
      include JSON::Serializable

      getter files : Array(Entry)
      getter total_disk_bytes : Int64
      getter total_vram : VramEstimate

      def initialize(@files : Array(Entry), @total_disk_bytes : Int64, @total_vram : VramEstimate)
      end
    end

    def self.collect_files(paths : Array(String), recursive : Bool = true) : Array(String)
      files = [] of String
      paths.each do |path|
        if File.file?(path)
          files << path
        elsif Dir.exists?(path)
          scan_dir(path, recursive, files)
        else
          raise Error.new("Path not found: '#{path}'")
        end
      end
      files.uniq!.sort!
    end

    def self.inspect_paths(paths : Array(String), jobs : Int32 = 4, include_unmatched : Bool = false) : Report
      file_paths = collect_files(paths)
      return Report.new([] of Entry, 0_i64, VramEstimate.zero) if file_paths.empty?

      entries = Array(Entry?).new(file_paths.size, nil)
      worker_count = Math.max(1, Math.min(jobs, file_paths.size))

      if worker_count <= 1 || file_paths.size <= 1
        file_paths.each_with_index do |path, idx|
          entries[idx] = inspect_single(path, include_unmatched)
        end
      else
        queue = Channel({Int32, String}).new(file_paths.size)
        done = Channel({Int32, Entry?, Exception?}).new(file_paths.size)
        file_paths.each_with_index { |path, idx| queue.send({idx, path}) }
        queue.close

        worker_count.times do
          spawn do
            while item = queue.receive?
              idx, path = item
              begin
                done.send({idx, inspect_single(path, include_unmatched), nil})
              rescue ex : Exception
                done.send({idx, nil, ex})
              end
            end
          end
        end

        first_err : Exception? = nil
        file_paths.size.times do
          idx, entry, err = done.receive
          if err
            first_err ||= err
          else
            entries[idx] = entry
          end
        end
        if err = first_err
          raise err
        end
      end

      final_entries = entries.compact
      total_disk = 0_i64
      total_vram = VramEstimate.zero
      final_entries.each do |entry|
        total_disk += entry.file_size
        total_vram = total_vram + entry.vram
      end

      Report.new(final_entries, total_disk, total_vram)
    end

    private def self.inspect_single(path : String, include_unmatched : Bool) : Entry
      info = Luster.inspect_file(path)
      vram = VramEstimate.from_image_info(info)
      _, slot = PBR::Detector.classify(path)
      effective_slot = (slot.unknown? && include_unmatched) ? PBR::Slot::Data : slot
      Entry.new(info, vram, role: effective_slot.label)
    end

    private def self.scan_dir(dir : String, recursive : Bool, collected : Array(String)) : Nil
      Dir.children(dir).sort.each do |entry|
        next if entry.starts_with?('.')
        full = File.join(dir, entry)
        if File.directory?(full)
          scan_dir(full, true, collected) if recursive
        elsif File.file?(full) && Format.from_extension?(full)
          collected << full
        end
      end
    end
  end
end
