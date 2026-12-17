module Luster
  module PBR
    # Recognized PBR texture slot types.
    enum Slot
      Albedo
      NormalGL
      NormalDX
      AO
      Roughness
      Glossiness
      Metallic
      Emissive
      Height
      ORM
      Data
      Skybox
      Unknown

      def normal? : Bool
        self == NormalGL || self == NormalDX
      end

      def orm? : Bool
        self == ORM || self == AO || self == Roughness || self == Glossiness || self == Metallic
      end

      def data? : Bool
        self == Data
      end

      def skybox? : Bool
        self == Skybox
      end

      def srgb? : Bool
        self == Albedo || self == Emissive
      end

      def linear? : Bool
        !srgb? && self != Unknown && self != Skybox
      end

      def label : String
        case self
        in Albedo     then "albedo"
        in NormalGL   then "normal_gl"
        in NormalDX   then "normal_dx"
        in AO         then "ao"
        in Roughness  then "roughness"
        in Glossiness then "glossiness"
        in Metallic   then "metallic"
        in Emissive   then "emissive"
        in Height     then "height"
        in ORM        then "orm"
        in Data       then "data"
        in Skybox     then "skybox"
        in Unknown    then "unknown"
        end
      end
    end

    # Classifies PBR texture filenames by suffix conventions (AmbientCG, Poly Haven, Substance, Godot).
    module Detector
      # Ordered longest-first so compound suffixes (e.g. `_normal_dx`, `_mixed_ao`) match before shorter ones.
      SUFFIX_RULES = [
        {"occlusion_roughness_metallic", Slot::ORM},
        {"occlusionroughnessmetallic", Slot::ORM},
        {"ambient_occlusion", Slot::AO},
        {"ambientocclusion", Slot::AO},
        {"normal_directx", Slot::NormalDX},
        {"normaldirectx", Slot::NormalDX},
        {"normal_opengl", Slot::NormalGL},
        {"normalopengl", Slot::NormalGL},
        {"displacement", Slot::Height},
        {"glossiness", Slot::Glossiness},
        {"base_color", Slot::Albedo},
        {"base-color", Slot::Albedo},
        {"roughness", Slot::Roughness},
        {"metalness", Slot::Metallic},
        {"normal_dx", Slot::NormalDX},
        {"normal_gl", Slot::NormalGL},
        {"basecolor", Slot::Albedo},
        {"occlusion", Slot::AO},
        {"normaldx", Slot::NormalDX},
        {"normalgl", Slot::NormalGL},
        {"equirect", Slot::Skybox},
        {"emissive", Slot::Emissive},
        {"emission", Slot::Emissive},
        {"metallic", Slot::Metallic},
        {"mixed_ao", Slot::AO},
        {"mixedao", Slot::AO},
        {"diffuse", Slot::Albedo},
        {"nor_dx", Slot::NormalDX},
        {"nor_gl", Slot::NormalGL},
        {"normal", Slot::NormalGL},
        {"height", Slot::Height},
        {"albedo", Slot::Albedo},
        {"skybox", Slot::Skybox},
        {"envmap", Slot::Skybox},
        {"rough", Slot::Roughness},
        {"gloss", Slot::Glossiness},
        {"metal", Slot::Metallic},
        {"color", Slot::Albedo},
        {"emit", Slot::Emissive},
        {"bump", Slot::Height},
        {"disp", Slot::Height},
        {"diff", Slot::Albedo},
        {"data", Slot::Data},
        {"hdri", Slot::Skybox},
        {"col", Slot::Albedo},
        {"nrm", Slot::NormalGL},
        {"nor", Slot::NormalGL},
        {"rgh", Slot::Roughness},
        {"met", Slot::Metallic},
        {"orm", Slot::ORM},
        {"arm", Slot::ORM},
        {"ao", Slot::AO},
      ]

      DELIMITERS = {'_', '-', '.', ' '}

      # Classifies a filename into `{material_stem, Slot, bare?}`, where `bare?` is true
      # if the basename had no prefix before the role keyword (e.g. `normal.png`).
      def self.classify_detailed(filename : String) : {String, Slot, Bool}
        base = File.basename(filename, File.extname(filename))
        lower = base.downcase

        SUFFIX_RULES.each do |suffix, slot|
          next unless lower.ends_with?(suffix)
          prefix_len = base.size - suffix.size
          if prefix_len == 0
            return {base, slot, true}
          end
          delim = base[prefix_len - 1]
          if DELIMITERS.includes?(delim)
            stem = base[0...(prefix_len - 1)].rstrip("_-. ")
            stem = base[0...prefix_len] if stem.empty?
            return {stem, slot, false}
          end
        end

        if File.extname(filename).downcase == ".hdr"
          return {base, Slot::Skybox, false}
        end

        {base, Slot::Unknown, false}
      end

      # Classifies a filename into `{material_stem, Slot}`.
      def self.classify(filename : String) : {String, Slot}
        stem, slot, _bare = classify_detailed(filename)
        {stem, slot}
      end

      # Discovers PBR material sets in `dir` grouped by material stem.
      # When `recursive` is true, subdirectories are traversed and nested stems
      # are prefixed with their forward-slash relative directory path.
      # When `include_unmatched` is true, unrecognized raster files are discovered as
      # generic linear `Slot::Data` sets.
      def self.discover_sets(dir : String, recursive : Bool = false, include_unmatched : Bool = false) : Array(Set)
        raise Error.new("Directory '#{dir}' does not exist") unless Dir.exists?(dir)

        discovered = [] of Set
        scan_sets(dir, "", recursive, include_unmatched, discovered)
        discovered.sort_by!(&.name)
      end

      private def self.scan_sets(
        dir : String,
        rel_prefix : String,
        recursive : Bool,
        include_unmatched : Bool,
        discovered : Array(Set),
      ) : Nil
        named_groups = Hash(String, Hash(Slot, String)).new { |hash, key| hash[key] = {} of Slot => String }
        bare_slots = {} of Slot => String
        unmatched = [] of {String, String}

        Dir.children(dir).sort.each do |entry|
          next if entry.starts_with?('.')
          path = File.join(dir, entry)
          if File.directory?(path)
            if recursive
              next_prefix = rel_prefix.empty? ? entry : "#{rel_prefix}/#{entry}"
              scan_sets(path, next_prefix, true, include_unmatched, discovered)
            end
          elsif File.file?(path) && Format.from_extension?(path)
            stem, slot, bare = classify_detailed(entry)
            if slot.skybox?
              file_stem = File.basename(entry, File.extname(entry))
              key = rel_prefix.empty? ? file_stem : "#{rel_prefix}/#{file_stem}"
              discovered << Set.new(name: key, slots: {Slot::Skybox => path}, preserve_filename: true)
            elsif slot.unknown?
              unmatched << {stem, path} if include_unmatched
            elsif bare
              bare_slots[slot] ||= path
            else
              key = rel_prefix.empty? ? stem : "#{rel_prefix}/#{stem}"
              named_groups[key][slot] ||= path
            end
          end
        end

        if !named_groups.empty?
          shared_normal_slot : Slot? = nil
          shared_normal_path : String? = nil
          if p = bare_slots[Slot::NormalGL]?
            shared_normal_slot = Slot::NormalGL
            shared_normal_path = p
          elsif p = bare_slots[Slot::NormalDX]?
            shared_normal_slot = Slot::NormalDX
            shared_normal_path = p
          end

          attached_shared = false
          named_groups.keys.sort!.each do |name|
            slots = named_groups[name]
            shared = ::Set(Slot).new
            if (ns = shared_normal_slot) && (np = shared_normal_path) && !slots.has_key?(Slot::NormalGL) && !slots.has_key?(Slot::NormalDX)
              slots[ns] = np
              shared << ns
              attached_shared = true
            end
            discovered << Set.new(name: name, slots: slots, shared_slots: shared)
          end

          bare_slots.keys.sort_by!(&.label).each do |slot|
            path = bare_slots[slot]
            if (slot == Slot::NormalGL || slot == Slot::NormalDX) && attached_shared && slot == shared_normal_slot
              next
            end
            stem = File.basename(path, File.extname(path))
            key = rel_prefix.empty? ? stem : "#{rel_prefix}/#{stem}"
            discovered << Set.new(name: key, slots: {slot => path}, preserve_filename: true)
          end
        elsif !bare_slots.empty?
          folder_stem = File.basename(File.expand_path(dir))
          folder_stem = "material" if folder_stem.empty? || folder_stem == "/"
          key = rel_prefix.empty? ? folder_stem : "#{rel_prefix}/#{folder_stem}"
          discovered << Set.new(name: key, slots: bare_slots)
        end

        unmatched.each do |stem, path|
          key = rel_prefix.empty? ? stem : "#{rel_prefix}/#{stem}"
          discovered << Set.new(name: key, slots: {Slot::Data => path}, preserve_filename: true)
        end
      end
    end
  end
end
