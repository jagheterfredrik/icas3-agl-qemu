import com.sun.jdi.*;
import com.sun.jdi.connect.*;
import java.util.*;

/** java Fields.java HOST PORT CLASS [path.to.field ...]: fields of the instances of CLASS (or of a field path). */
public class Fields {
    public static void main(String[] a) throws Exception {
        AttachingConnector c = Bootstrap.virtualMachineManager().attachingConnectors().stream()
                .filter(x -> x.name().equals("com.sun.jdi.SocketAttach")).findFirst().get();
        Map<String, Connector.Argument> args = c.defaultArguments();
        args.get("hostname").setValue(a[0]); args.get("port").setValue(a[1]);
        VirtualMachine vm = c.attach(args);
        try {
            List<ReferenceType> ts = vm.classesByName(a[2]);
            if (ts.isEmpty()) { System.out.println("not loaded: " + a[2]); return; }
            for (ObjectReference o : ts.get(0).instances(5)) {
                Value v = o;
                for (int i = 3; i < a.length; i++) {
                    ObjectReference r = (ObjectReference) v;
                    v = r.getValue(r.referenceType().fieldByName(a[i]));
                }
                dump(v);
            }
        } finally { vm.dispose(); }
    }

    static void dump(Value v) {
        if (!(v instanceof ObjectReference) || v instanceof StringReference) { System.out.println(v); return; }
        ObjectReference o = (ObjectReference) v;
        System.out.println(o.referenceType().name() + " @" + o.uniqueID());
        if (o instanceof ArrayReference) {
            ArrayReference ar = (ArrayReference) o;
            for (int i = 0; i < Math.min(ar.length(), 50); i++) System.out.println("  [" + i + "] " + ar.getValue(i));
            return;
        }
        for (Field f : o.referenceType().allFields()) {
            if (f.isStatic()) continue;
            Value fv = o.getValue(f);
            String s = String.valueOf(fv);
            System.out.println("  " + f.name() + " = " + (s.length() > 160 ? s.substring(0, 160) : s));
        }
    }
}
