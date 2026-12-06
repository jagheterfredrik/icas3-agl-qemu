import com.sun.jdi.*;
import com.sun.jdi.connect.*;
import java.util.*;

/** java Threads.java HOST PORT [filter]: stack of every thread (VM suspended briefly). */
public class Threads {
    public static void main(String[] a) throws Exception {
        AttachingConnector c = Bootstrap.virtualMachineManager().attachingConnectors().stream()
                .filter(x -> x.name().equals("com.sun.jdi.SocketAttach")).findFirst().get();
        Map<String, Connector.Argument> args = c.defaultArguments();
        args.get("hostname").setValue(a[0]); args.get("port").setValue(a[1]);
        VirtualMachine vm = c.attach(args);
        String filter = a.length > 2 ? a[2] : null;
        vm.suspend();
        try {
            for (ThreadReference t : vm.allThreads()) {
                StringBuilder sb = new StringBuilder("\"" + t.name() + "\" status=" + t.status() + "\n");
                try {
                    for (StackFrame f : t.frames()) {
                        Location l = f.location();
                        sb.append("    at ").append(l.declaringType().name()).append('.').append(l.method().name())
                          .append(':').append(l.lineNumber()).append('\n');
                    }
                } catch (Exception e) { sb.append("    (" + e + ")\n"); }
                if (filter == null || sb.toString().contains(filter)) System.out.print(sb);
            }
        } finally { vm.resume(); vm.dispose(); }
    }
}
