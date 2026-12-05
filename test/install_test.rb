require "minitest/autorun"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"

class InstallTest < Minitest::Test
  INSTALLER = File.expand_path("../install.sh", __dir__)

  def test_installs_latest_and_preserves_launcher_when_a_new_archive_fails_verification
    Dir.mktmpdir("facet install ") do |directory|
      create_release(directory, "0.1.0")
      create_release(directory, "0.2.0")
      tools = File.join(directory, "tools")
      Dir.mkdir(tools)
      executable(tools, "curl", <<~'SH')
        #!/bin/sh
        while [ "$#" -gt 0 ]; do
          case "$1" in
            -o) output=$2; shift ;;
            -w) shift ;;
            https://*) url=$1 ;;
          esac
          shift
        done
        case "$url" in
          */releases/latest) printf '%s' "${url%/latest}/tag/v0.1.0" ;;
          */releases/download/v*/*)
            file=${url##*/}
            cp "$FIXTURE_RELEASES/$file" "$output"
            ;;
          *) exit 2 ;;
        esac
      SH
      executable(tools, "uname", <<~'SH')
        #!/bin/sh
        case "$1" in
          -s) echo Linux ;;
          -m) echo x86_64 ;;
        esac
      SH

      environment = {"PATH" => "#{tools}:#{ENV.fetch("PATH")}", "FIXTURE_RELEASES" => directory,
                     "FACET_INSTALL_DIR" => File.join(directory, "installed"),
                     "FACET_BIN_DIR" => File.join(directory, "bin")}
      launcher = File.join(directory, "bin/facet")
      2.times do
        output, status = Open3.capture2e(environment, "bash", INSTALLER)
        assert status.success?, output
        assert_includes File.readlink(launcher), "facet-0.1.0-x86_64-linux"
      end
      File.write(File.join(directory, "facet-0.2.0-x86_64-linux.tar.gz.sha256"), "0" * 64)
      output, status = Open3.capture2e(environment, "bash", INSTALLER, "0.2.0")
      refute status.success?
      assert_includes output, "archive checksum mismatch"
      assert_includes File.readlink(launcher), "facet-0.1.0-x86_64-linux"
      assert_equal ["facet-0.1.0-x86_64-linux"], Dir.children(environment.fetch("FACET_INSTALL_DIR"))
    end
  end

  private

  def create_release(directory, version)
    name = "facet-#{version}-x86_64-linux"
    FileUtils.mkdir_p(File.join(directory, name, "bin"))
    executable(File.join(directory, name, "bin"), "facet", "#!/bin/sh\nexit 0\n")
    archive = "#{name}.tar.gz"
    system("tar", "-czf", archive, name, chdir: directory, exception: true)
    digest = Digest::SHA256.file(File.join(directory, archive)).hexdigest
    File.write(File.join(directory, "#{archive}.sha256"), "#{digest}\n")
  end

  def executable(directory, name, source)
    path = File.join(directory, name)
    File.write(path, source)
    File.chmod(0o755, path)
  end
end
