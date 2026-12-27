# frozen_string_literal: true

require "mkmf"
require "fileutils"
require "rbconfig"
require "shellwords"

source_dir = File.expand_path("../minimap2", __dir__)
build_dir = File.expand_path("build/minimap2", Dir.pwd)

abort "minimap2 sources are missing; initialize the git submodule" unless File.file?(File.join(source_dir, "minimap.h"))
abort "zlib is required to build ruby-minimap2" unless have_library("z", "gzopen")
have_func("log") || have_library("m", "log")
if !(RbConfig::CONFIG.fetch("host_os") =~ /mswin/) && !(have_func("pthread_create") || have_library("pthread",
                                                                                                    "pthread_create"))
  abort "pthread is required to build ruby-minimap2"
end

FileUtils.rm_rf(build_dir)
FileUtils.mkdir_p(build_dir)
FileUtils.cp_r(Dir.glob(File.join(source_dir, "*")), build_dir)

# Multiple mapping workers can reach the x86 dispatcher's lazy CPU cache.
dispatch_file = File.join(build_dir, "ksw2_dispatch.c")
dispatch = File.binread(dispatch_file)
cache_declaration = "static int ksw_simd = -1;"
cache_lookup = "if (ksw_simd < 0) ksw_simd = x86_simd();"
abort "unexpected minimap2 SIMD dispatcher" unless dispatch.include?(cache_declaration) && dispatch.scan(cache_lookup).size == 3

dispatch.sub!(cache_declaration, <<~C.chomp)
  #include <stdatomic.h>
  static atomic_int ksw_simd = -1;
  static int x86_simd(void);

  static int cached_x86_simd(void)
  {
      int simd = atomic_load_explicit(&ksw_simd, memory_order_relaxed);
      if (simd < 0) {
          simd = x86_simd();
          atomic_store_explicit(&ksw_simd, simd, memory_order_relaxed);
      }
      return simd;
  }
C
dispatch.gsub!(cache_lookup, "int simd = cached_x86_simd();")
dispatch.gsub!("ksw_simd & SIMD_", "simd & SIMD_")
File.binwrite(dispatch_file, dispatch)

host_cpu = RbConfig::CONFIG.fetch("host_cpu")
cflags = %w[-O2 -fPIC]
cflags.concat(Shellwords.split(RbConfig::CONFIG["ARCH_FLAG"].to_s))
make_args = ["libminimap2.a", "CC=#{RbConfig::CONFIG.fetch('CC')}"]
make_args << "AR=#{RbConfig::CONFIG['AR']}" unless RbConfig::CONFIG["AR"].to_s.empty?

case host_cpu
when /arm64|aarch64/
  make_args.concat(["aarch64=1", "INCLUDES=-Isse2neon"])
  cflags.concat(%w[-D_FILE_OFFSET_BITS=64 -fsigned-char])
when /arm/
  make_args.concat(["arm_neon=1", "INCLUDES=-Isse2neon"])
  cflags.concat(%w[-D_FILE_OFFSET_BITS=64 -mfpu=neon -fsigned-char])
end
make_args << "CFLAGS=#{cflags.join(' ')}"

Dir.chdir(build_dir) do
  abort "failed to build bundled minimap2" unless system(RbConfig::CONFIG.fetch("MAKE", "make"), *make_args)
end

$INCFLAGS << " -I#{build_dir.quote}"
$LOCAL_LIBS << " #{File.join(build_dir, 'libminimap2.a').quote}"
$defs << "-DRUBY_MINIMAP2_TESTING" if enable_config("testing", false)

create_makefile("minimap2/minimap2_ext")
