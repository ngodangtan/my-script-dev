#!/usr/bin/perl
# Filters the app's console output for hotreload-ios.sh.
#
# - Your own output (print, debugPrint, NSLog) passes through unchanged.
# - InjectionIII's step-by-step lines are folded into one status line per save:
#     🔥 Injected HomeViewController.swift in 0.6s · reloaded HomeViewController
#     ❌ HomeViewController.swift: compile error, not injected …
# - When InjectionIII is ready it writes one throwaway file, because InjectionIII
#   ignores the first file change after each launch (it uses it to find the
#   build log). Your first real save then injects.
#
# Environment (set by hotreload-ios.sh):
#   HR_VERBOSE=1    also print every raw InjectionIII line
#   HR_PRIME_DIR    private folder InjectionIII watches, for the throwaway file
#   HR_BUNDLE_ID    the app's bundle id (hides simctl's "com.example.App: 1234" line)
#   HR_NEW_FILES    if set: a saved file that isn't in the last build (new or renamed)
#                   is appended to this file, and hotreload-ios.sh rebuilds and relaunches
use strict;
use warnings;
use IO::Select;
use Time::HiRes qw(time stat);

$| = 1;
my $verbose   = $ENV{HR_VERBOSE} ? 1 : 0;
my $prime_dir = $ENV{HR_PRIME_DIR} // '';
my $bundle_id = $ENV{HR_BUNDLE_ID} // '';
my $new_files = $ENV{HR_NEW_FILES} // '';

my ($GREEN, $RED, $YELLOW, $DIM, $OFF) = ("\e[1;32m", "\e[1;31m", "\e[33m", "\e[2m", "\e[0m");

my $inj;            # the injection in progress: {file, start, types, reload, loaded, last}
my $in_errors = 0;  # printing compiler output after a failed compile
my $in_explain = 0; # skipping InjectionIII's numbered "This could be due to…" list
my $primed    = 0;
my $IDLE      = 0.8;  # finish a status line this long after InjectionIII goes quiet

sub base { my $p = shift; $p =~ s{.*/}{}; $p }

sub out { print @_, "\n" }

# A status line for a successful injection.
sub finish {
    return unless $inj;
    my $i = $inj;
    $inj = undef;
    return if $i->{failed} || !$i->{loaded};
    my $secs = sprintf '%.1f', time - $i->{start};
    my $line = "🔥 Injected $i->{file} in ${secs}s";
    $line .= " · $i->{reload}" if $i->{reload};
    out "$GREEN$line$OFF";
}

sub prime {
    return if $primed || $prime_dir eq '' || !-d $prime_dir;
    $primed = 1;
    my $pid = fork;
    return if !defined $pid || $pid;   # parent (or fork failed) carries on
    # Child: wait a moment so the file watcher is running, then make the change.
    Time::HiRes::sleep(0.5);
    if (open my $fh, '>', "$prime_dir/prime.swift") {
        print $fh "// Written by hotreload-ios to use up InjectionIII's ignored first change.\n";
        close $fh;
    }
    Time::HiRes::sleep(0.5);
    out "$GREEN🔥 Hot reload ready: save a .swift file to inject.$OFF";
    exit 0;
}

my $shown;   # this line was already printed raw (verbose mode)
sub pass { my $line = shift; out $line unless $shown; }

sub handle {
    my $line = shift;
    $line =~ s/\r+$//;
    $shown = 0;

    # InjectionIII's file watcher is running: make the throwaway change.
    # (Checked first: this line lists the watched folders, the prime folder too.)
    if ($line =~ /^💉 Standalone InjectionIII available/) {
        out "$DIM$line$OFF" if $verbose;
        prime();
        return;
    }

    # Lines about the throwaway file never matter.
    if ($prime_dir ne '' && index($line, $prime_dir) >= 0) {
        out "$DIM$line$OFF" if $verbose;
        return;
    }
    if ($verbose && $line =~ /^💉|^🔥 AutoReload/) { out "$DIM$line$OFF"; $shown = 1; }

    # InjectionIII's long explanation after "Could not locate compile command":
    # the ❌ line already says what to do.
    if ($in_explain && $line =~ /^(This could be due to|\d+\. |Whatever the problem)/) {
        pass $line if $verbose;
        $in_explain = 0 if $line =~ /^Whatever the problem/;
        return;
    }
    $in_explain = 0;

    # Compiler output after "Re-compilation failed", until InjectionIII speaks again.
    if ($in_errors && $line !~ /^💉/) {
        out $line =~ /\berror:/ ? "$RED$line$OFF" : $line;
        return;
    }
    $in_errors = 0;

    if ($line =~ /^💉 Compiling (.+?)\s*$/) {
        my $path = $1;
        my $name = base($path);
        if (!$inj || $inj->{file} ne $name) {
            finish();
            # Time from the save itself: the file's modification time.
            my $mtime = (stat $path)[9];
            my $start = ($mtime && time - $mtime < 30) ? $mtime : time;
            $inj = { file => $name, start => $start, types => [], last => time };
        }
    }
    elsif ($line =~ /^💉 (Loading \.dylib|Loaded \.dylib|Interposed \d+)/) {
        if ($inj) { $inj->{loaded} = 1; $inj->{last} = time; }
        else { pass $line; }
    }
    elsif ($line =~ /^💉 Injected type #\d+ '(.+)'/) {
        if ($inj) { push @{ $inj->{types} }, $1; $inj->{loaded} = 1; $inj->{last} = time; }
        else { pass $line; }
    }
    elsif ($line =~ /^🔥 AutoReload: reloaded (\S+)(.*)$/) {
        my ($cls, $rest) = ($1, $2);
        $cls =~ s/^.*\.//;
        if ($inj) {
            $inj->{reload} = "reloaded $cls" . ($rest =~ /Rx/ ? ' (Rx bindings reset)' : '');
            finish();
        } else {
            pass $line;
        }
    }
    elsif ($line =~ /^🔥 AutoReload:/) {
        finish();      # e.g. "is a SwiftUI screen": show it after the status line
        pass $line;
    }
    elsif ($line =~ /^💉 ⚠️ Re-compilation failed/) {
        my $name = $inj ? $inj->{file} : 'The file';
        $inj->{failed} = 1 if $inj;
        $inj = undef;
        $in_errors = 1;
        out "$RED❌ $name: compile error, not injected. Fix it and save again.$OFF";
    }
    elsif ($line =~ /^💉 ⚠️ Could not locate compile command for (?:"([^"]+)"|(\S+))/) {
        my $path = $1 // $2;
        $inj = undef;
        $in_explain = 1;
        # Hand the file to hotreload-ios.sh, which rebuilds and relaunches (and says so).
        if ($new_files ne '' && open my $fh, '>>', $new_files) {
            print $fh "$path\n";
            close $fh;
        } else {
            out "$RED❌ ${\ base($path)} isn't in the last build (new or renamed file?). Press r to rebuild, then save again.$OFF";
        }
    }
    elsif ($line =~ /^💉 ⚠️ Recompilation failing|^💉 ⚠️ Project file .* -interposable|^💉 Using logs:|^💉 Unable to connect to InjectionIII app|InjectionClient\/Could not connect|^🔥 AutoReload helper loaded/) {
        # Noise, already covered, or wrong here (the script passes -interposable itself).
    }
    elsif ($bundle_id ne '' && $line =~ /^\Q$bundle_id\E: \d+$/) {
        pass $line if $verbose;   # simctl's "bundle id: pid" line
    }
    elsif ($line =~ /^objc\[\d+\]: Class .* is implemented in both/ && $inj) {
        # Expected while a new .dylib loads ("Ignore any duplicate class warning").
    }
    elsif ($line =~ /^💉/) {
        # Anything else from InjectionIII: errors in red, warnings in yellow.
        return if $shown;
        if ($line =~ /error|failed|fail/i) {
            $inj = undef;
            out "$RED$line$OFF";
        } elsif ($line =~ /⚠️/) {
            out "$YELLOW$line$OFF";
        } else {
            out $line;
        }
    }
    else {
        pass $line;   # the app's own output
    }
}

my $sel = IO::Select->new(\*STDIN);
my $buf = '';
while (1) {
    if ($sel->can_read(0.25)) {
        my $n = sysread STDIN, $buf, 65536, length $buf;
        last if !$n;
        while ((my $nl = index $buf, "\n") >= 0) {
            handle(substr $buf, 0, $nl);
            substr($buf, 0, $nl + 1) = '';
        }
    } else {
        # Quiet: show a partial line (print without a newline), finish a pending status line.
        if ($buf ne '') { print $buf; $buf = ''; }
        finish() if $inj && $inj->{loaded} && time - $inj->{last} > $IDLE;
    }
}
handle($buf) if $buf ne '';
finish();
