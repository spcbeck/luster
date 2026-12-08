require "path"

module Luster
  module Godot
    # Emits Godot 4 `ORMMaterial3D` `.tres` resource files with `res://` relative paths.
    module MaterialEmitter
      def self.res_path(file_path : String, res_root : String) : String
        root_abs = Path.new(File.expand_path(res_root)).normalize
        file_abs = Path.new(File.expand_path(file_path)).normalize
        rel = file_abs.relative_to(root_abs).to_s.tr("\\", "/")

        if rel == "." || rel == ".." || rel.starts_with?("../")
          raise ValidationError.new("Texture path '#{file_path}' is outside Godot res_root '#{res_root}'")
        end

        "res://#{rel}"
      end

      def self.emit(
        res_root : String,
        albedo_path : String? = nil,
        orm_path : String? = nil,
        normal_path : String? = nil,
        emissive_path : String? = nil,
      ) : String
        ext_resources = [] of {String, String, String} # {type, res_path, id}
        props = [] of String

        if p = albedo_path
          id = "#{ext_resources.size + 1}_albedo"
          ext_resources << {"Texture2D", res_path(p, res_root), id}
          props << "albedo_texture = ExtResource(\"#{id}\")"
        end

        if p = orm_path
          id = "#{ext_resources.size + 1}_orm"
          ext_resources << {"Texture2D", res_path(p, res_root), id}
          props << "orm_texture = ExtResource(\"#{id}\")"
        end

        if p = normal_path
          id = "#{ext_resources.size + 1}_normal"
          ext_resources << {"Texture2D", res_path(p, res_root), id}
          props << "normal_enabled = true"
          props << "normal_texture = ExtResource(\"#{id}\")"
        end

        if p = emissive_path
          id = "#{ext_resources.size + 1}_emissive"
          ext_resources << {"Texture2D", res_path(p, res_root), id}
          props << "emission_enabled = true"
          props << "emission_texture = ExtResource(\"#{id}\")"
        end

        load_steps = ext_resources.size + 1

        String.build do |io|
          io << "[gd_resource type=\"ORMMaterial3D\" load_steps=" << load_steps << " format=3]\n"
          unless ext_resources.empty?
            io << "\n"
            ext_resources.each do |res_type, path, res_id|
              io << "[ext_resource type=\"" << res_type << "\" path=\"" << path << "\" id=\"" << res_id << "\"]\n"
            end
          end
          io << "\n[resource]\n"
          props.each do |prop|
            io << prop << "\n"
          end
        end
      end

      def self.write(
        output_path : String,
        res_root : String,
        albedo_path : String? = nil,
        orm_path : String? = nil,
        normal_path : String? = nil,
        emissive_path : String? = nil,
      ) : Nil
        content = emit(
          res_root: res_root,
          albedo_path: albedo_path,
          orm_path: orm_path,
          normal_path: normal_path,
          emissive_path: emissive_path
        )
        dir = File.dirname(output_path)
        Luster.mkdir_p(dir)
        File.write(output_path, content)
      rescue ex : File::Error
        raise Error.new("Cannot write '#{output_path}': #{ex.message}")
      end
    end
  end
end
