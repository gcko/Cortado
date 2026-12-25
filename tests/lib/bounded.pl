# Run one render under a wall-clock limit. See tests/lib/bounded.sh.
#   perl bounded.pl <limit-seconds> <stall-log> <suite-pid> <label> command...
# A render still running at the limit has its whole process tree killed (not
# its process group: that is the suite's), is named on stderr and in the stall
# log, and the suite shell is sent USR1 so it counts a failure.
use strict;
use warnings;

my ($limit, $log, $suite, $label, @command) = @ARGV;
my $child = fork;
die "bounded.pl: fork: $!\n" unless defined $child;
if (!$child) {
    exec { $command[0] } @command;
    die "bounded.pl: $command[0]: $!\n";
}

local $SIG{ALRM} = sub {
    # Stop each process before listing again, so none can start another unseen.
    my %tree = ($child => 1);
    kill 'STOP', $child;
    my $grew = 1;
    while ($grew) {
        $grew = 0;
        for (`/bin/ps -A -o pid= -o ppid=`) {
            my ($pid, $parent) = split;
            next if $tree{$pid} || !$tree{$parent};
            kill 'STOP', $pid;
            $tree{$pid} = $grew = 1;
        }
    }
    kill 'KILL', keys %tree;
    my $message = "render stalled: still running after ${limit}s at $label";
    print STDERR "$message\n";
    if (open my $out, '>>', $log) {
        print {$out} "$message\n";
        close $out;
    }
    kill 'USR1', $suite;
    exit 124;
};
alarm $limit;
waitpid $child, 0;
alarm 0;
# End the way the render did, so the caller sees the same status.
my $signal = $? & 127;
if ($signal) {
    $SIG{$_} = 'DEFAULT' for grep { !/^(KILL|STOP|ZERO)$/ } keys %SIG;
    kill $signal, $$;
}
exit($signal ? 128 + $signal : $? >> 8);
