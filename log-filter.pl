#!/usr/bin/perl
# Filters the app's console output for hotreload-ios.sh.
#
# - Your own output (print, debugPrint, NSLog) passes through unchanged.
# - InjectionNext's step-by-step lines are folded into one status line per save:
#     🔥 Injected HomeViewController.swift in 0.6s · reloaded HomeViewController
#     ❌ HomeViewController.swift: compile error, not injected …
# - When InjectionNext is ready it writes one throwaway file, because InjectionNext
#   ignores the first file change after each launch (it uses it to find the
#   build log). Your first real save then injects.
#
# InjectionNext prefixes its lines with "🔥 ", like AutoReload ("🔥 AutoReload: …"),
# so AutoReload's lines are always matched first.
#
# Environment (set by hotreload-ios.sh):
#   HR_VERBOSE=1     also print every raw InjectionNext line
#   HR_PRIME_DIR     private folder InjectionNext watches, for the throwaway file
#   HR_BUNDLE_ID     the app's bundle id (hides simctl's "com.example.App: 1234" line)
#   HR_PROJECT_DIR   the project folder (to find the full path of a saved file)
#   HR_SOURCE_DIRS   development pods and packages outside the project folder that
#                    InjectionNext also watches, one per line (searched the same way)
#   HR_NEW_FILES     if set: a saved file InjectionNext has no compile command for (new
#                    or renamed, or a framework file last built by ⌘R) is appended to
#                    this file, and hotreload-ios.sh rebuilds and relaunches
use strict;
use warnings;
use IO::Select;
use File::Find ();
use Time::HiRes qw(time stat);

$| = 1;
my $verbose     = $ENV{HR_VERBOSE} ? 1 : 0;
my $prime_dir   = $ENV{HR_PRIME_DIR} // '';
my $bundle_id   = $ENV{HR_BUNDLE_ID} // '';
my $project_dir = $ENV{HR_PROJECT_DIR} // '';
my @source_dirs = grep { $_ ne '' } split /\n/, ($ENV{HR_SOURCE_DIRS} // '');
my $new_files   = $ENV{HR_NEW_FILES} // '';

my $PRIME_FILE = 'hotreload-ios-prime.swift';
my ($GREEN, $RED, $YELLOW, $DIM, $OFF) = ("\e[1;32m", "\e[1;31m", "\e[33m", "\e[2m", "\e[0m");

my $inj;            # the injection in progress: {file, start, reload, loaded, last, prime}
my $fail;           # a failed compile not reported yet: {file, lines, last, prime}
my $in_errors  = 0; # collecting compiler output after "Compilation failed"
my $skip_blank = 0; # swallow the empty line after a hidden multi-line message
my $primed     = 0;
my $IDLE       = 0.8;  # finish a status line this long after InjectionNext goes quiet

sub base { my $p = shift; $p =~ s{.*/}{}; $p }

sub out { print @_, "\n" }

# A status line for a successful injection.
sub finish {
    return unless $inj;
    my $i = $inj;
    $inj = undef;
    return if $i->{prime} || !$i->{loaded};
    my $secs = sprintf '%.1f', time - $i->{start};
    my $line = "🔥 Injected $i->{file} in ${secs}s";
    $line .= " · $i->{reload}" if $i->{reload};
    out "$GREEN$line$OFF";
}

# InjectionNext retries a failed compile once (after re-reading the build logs),
# so a failure is only reported when no retry follows.
sub report_failure {
    return unless $fail;
    my $f = $fail;
    $fail = undef;
    $in_errors = 0;
    return if $f->{prime};
    out "$RED❌ $f->{file}: compile error, not injected. Fix it and save again.$OFF";
    for my $l (@{ $f->{lines} }) {
        out $l =~ /\berror:/ ? "$RED$l$OFF" : $l;
    }
}

sub prime {
    return if $primed || $prime_dir eq '' || !-d $prime_dir;
    $primed = 1;
    my $pid = fork;
    return if !defined $pid || $pid;   # parent (or fork failed) carries on
    # Child: wait a moment so the file watcher is running, then make the change.
    Time::HiRes::sleep(0.5);
    if (open my $fh, '>', "$prime_dir/$PRIME_FILE") {
        print $fh "// Written by hotreload-ios to use up InjectionNext's ignored first change.\n";
        close $fh;
    }
    Time::HiRes::sleep(0.5);
    out "$GREEN🔥 Hot reload ready: save a .swift file to inject.$OFF";
    exit 0;
}

# InjectionNext only names the file ("[Foo.swift] Recompiling"). The saved file is
# the most recently modified file with that name in the project folder or in a
# development pod or package outside it.
sub saved_path {
    my $name = shift;
    my @roots = grep { $_ ne '' && -d $_ } ($project_dir, @source_dirs);
    return undef unless @roots;
    my ($best, $best_mtime);
    File::Find::find({
        wanted => sub {
            if (-d $_) {
                $File::Find::prune = 1
                    if $_ ne '.' && ($_ =~ /^\./ || $_ eq 'DerivedData' || $_ eq 'Pods' || $_ eq 'build');
                return;
            }
            return unless $_ eq $name;
            my $mtime = (stat $_)[9] // 0;
            if (!defined $best_mtime || $mtime > $best_mtime) {
                ($best, $best_mtime) = ($File::Find::name, $mtime);
            }
        },
    }, @roots);
    return $best;
}

# The saved file has no compile command in the last build (a new or renamed file).
sub not_in_build {
    my $i = $inj;
    $inj = undef;
    return if !$i || $i->{prime} || $i->{not_in_build}++;
    my $path = saved_path($i->{file});
    # Hand the file to hotreload-ios.sh, which rebuilds and relaunches (and says so).
    if ($path && $new_files ne '' && open my $fh, '>>', $new_files) {
        print $fh "$path\n";
        close $fh;
    } else {
        out "$RED❌ $i->{file} isn't in the last build (new or renamed file?). Press r to rebuild, then save again.$OFF";
    }
}

# InjectionNext found no build log with a command that compiles this file (a
# file of a framework whose last build was ⌘R's, which logs no compile commands,
# or a first save before any build log exists). Hand it to hotreload-ios.sh like
# a new file: the rebuild compiles it, which logs its command. Once per file.
my %no_command;
sub no_command {
    my $path = shift;
    $inj = undef;
    return if $no_command{$path}++;
    if ($new_files ne '' && open my $fh, '>>', $new_files) {
        print $fh "$path\n";
        close $fh;
    } else {
        out "$RED❌ " . base($path) . " has no compile command in the build logs. Press r to rebuild, then save again.$OFF";
    }
}

my $shown;   # this line was already printed raw (verbose mode)
sub pass { my $line = shift; out $line unless $shown; }

sub handle {
    my $line = shift;
    $line =~ s/\r+$//;
    $shown = 0;

    if ($skip_blank) {
        $skip_blank = 0;
        return if $line eq '';
    }

    # InjectionNext's file watcher is running: make the throwaway change.
    # (Checked first: this line lists the watched folders, the prime folder too.)
    if ($line =~ /^🔥 [^:]+: Watching for source changes under /) {
        out "$DIM$line$OFF" if $verbose;
        prime();
        return;
    }

    # Lines about the throwaway file never matter.
    if ($prime_dir ne '' && index($line, $prime_dir) >= 0) {
        out "$DIM$line$OFF" if $verbose;
        return;
    }
    if ($verbose && $line =~ /^🔥 /) { out "$DIM$line$OFF"; $shown = 1; }

    # Compiler output after "Compilation failed", until InjectionNext speaks again.
    if ($in_errors && $line !~ /^🔥 /) {
        push @{ $fail->{lines} }, $line if $fail && $line ne '';
        $fail->{last} = time if $fail;
        return;
    }
    $in_errors = 0;

    if ($line =~ /^🔥 AutoReload: reloaded (\S+)(.*)$/) {
        my ($cls, $rest) = ($1, $2);
        $cls =~ s/^.*\.//;
        if ($inj) {
            $inj->{reload} = "reloaded $cls" . ($rest =~ /Rx/ ? ' (Rx bindings reset)' : '');
            finish();
        } else {
            pass $line;
        }
    }
    elsif ($line =~ /^🔥 AutoReload helper loaded/) {
        # Noise.
    }
    elsif ($line =~ /^🔥 AutoReload: opened (.+)$/) {
        out "🔗 Opened $1";                       # OPEN_URL (D42)
    }
    elsif ($line =~ /^🔥 AutoReload: (couldn't open .+)$/) {
        out "$RED❌ \u$1$OFF";
    }
    elsif ($line =~ /^🔥 AutoReload:/) {
        finish();      # e.g. "is a SwiftUI screen": show it after the status line
        pass $line;
    }
    elsif ($line =~ /^🔥 🔄 \[(.+?)\] Recompiling/) {
        my $name = $1;
        if ($fail && $fail->{file} eq $name) {
            $fail = undef;     # InjectionNext's retry: report its result instead
        } else {
            report_failure();
        }
        if (!$inj || $inj->{file} ne $name) {
            finish();
            $inj = { file => $name, start => time, last => time, prime => $name eq $PRIME_FILE };
        }
    }
    elsif ($line =~ /^🔥 ⚡ Compiled in /) {
        $inj->{last} = time if $inj;
    }
    elsif ($line =~ /^🔥 ✅ Hot reload complete/) {
        if ($inj) { $inj->{loaded} = 1; $inj->{last} = time; }
        else { pass $line; }
    }
    elsif ($line =~ /^🔥 ❌ Compilation failed/) {
        $fail = { file => ($inj ? $inj->{file} : 'The file'), lines => [], last => time,
                  prime => ($inj && $inj->{prime}) };
        $inj = undef;
        $in_errors = 1;
    }
    elsif ($line =~ /^🔥 ⚠️ Valid object path not found|^🔥 Log scanning failed/) {
        not_in_build();
    }
    elsif ($line =~ /^🔥 ⚠️ Could not locate command for (.+?\.swift)\. /) {
        no_command($1);
    }
    elsif ($line =~ /^🔥 ⚠️ Logs dir not initialised/) {
        # Followed by "Could not locate command", handled above.
    }
    elsif ($line =~ /^🔥 Processing command:/) {
        $skip_blank = 1;   # the long compile command, then an empty line
    }
    elsif ($line =~ /^🔥 \S+: Could not connect|^🔥 Unable to connect to app, running standalone|^🔥 +Received objectsBase|^🔥 +Setting derivedLog|^🔥 Ignore messages about duplicate classes|^🔥 Current log:|^🔥 Located object file|^🔥 ℹ️ Falling back to "builtin"|^🔥 ℹ️ With Xcode 16\.3\+|^🔥 ℹ️ Linking .* to |^🔥 ℹ️ No symbols replaced, have you added -Xlinker -interposable/) {
        # Noise, already covered, or wrong here (the script passes the build settings itself).
    }
    elsif ($bundle_id ne '' && $line =~ /^\Q$bundle_id\E: \d+$/) {
        pass $line if $verbose;   # simctl's "bundle id: pid" line
    }
    elsif ($line =~ /^objc\[\d+\]: Class .* is implemented in both/ && $inj) {
        # Expected while a new .dylib loads ("Ignore messages about duplicate classes").
    }
    elsif ($line =~ /^🔥 /) {
        # Anything else from InjectionNext: errors in red, warnings in yellow.
        return if $shown;
        return if $inj && $inj->{prime};
        if ($line =~ /❌|error|failed|fail/i) {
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
        report_failure() if $fail && time - $fail->{last} > $IDLE;
    }
}
handle($buf) if $buf ne '';
report_failure();
finish();
