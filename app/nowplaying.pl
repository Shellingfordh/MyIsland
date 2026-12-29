#!/usr/bin/perl
# MediaRemote on macOS 15.4+ only answers clients whose bundle id starts with
# com.apple. Load the helper into this system perl process and print its line.
use strict;
use warnings;
use DynaLoader;
use File::Basename qw(dirname);
use Cwd qw(abs_path);

my $dir = dirname(abs_path($0));
my $lib = "$dir/MyIslandNowPlaying.dylib";
DynaLoader::dl_load_file($lib, 0) or do {
  print "N\n";
  exit 1;
};
# The helper constructor prints the Now Playing line and exits.
print "N\n";
