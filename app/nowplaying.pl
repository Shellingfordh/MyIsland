#!/usr/bin/perl
# MediaRemote on macOS 15.4+ only answers clients whose bundle id starts with
# com.apple. Load the helper into this system perl process, then call it once;
# it streams Now Playing changes until stdin closes.
use strict;
use warnings;
use DynaLoader;
use File::Basename qw(dirname);
use Cwd qw(abs_path);

my $lib = dirname(abs_path($0)) . "/MyIslandNowPlaying.dylib";
my $handle = DynaLoader::dl_load_file($lib, 0) or die "cannot load $lib\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "mi_stream") or die "mi_stream missing\n";
DynaLoader::dl_install_xsub("main::mi_stream", $symbol);
main::mi_stream();
