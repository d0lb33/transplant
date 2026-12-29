// Only reflection closes the generic method. The AOT compiler must supply a
// shared body, including the constrained interface call on the local struct.
using System;
public static class Probe {
    public struct Pair<T> { public T A, B; }
    public interface IReader {
        void Set(Pair<long> first, Pair<int> second, int factor);
        long Get(Pair<long> delta);
    }
    public struct Reader : IReader {
        long value;
        public void Set(Pair<long> first, Pair<int> second, int factor) {
            value = (first.A - first.B) * factor + second.A - second.B;
        }
        public long Get(Pair<long> delta) { return value + delta.A - delta.B; }
    }
    public static long Invoke<T>() where T : struct, IReader {
        T reader = default(T);
        reader.Set(new Pair<long>{ A = 19, B = 6 }, new Pair<int>{ A = 9, B = 5 }, 3);
        return reader.Get(new Pair<long>{ A = 2, B = 3 });
    }
    public static int Run() {
        var method = typeof(Probe).GetMethod("Invoke").MakeGenericMethod(typeof(Reader));
        return (long)method.Invoke(null, null) == 42 ? 0 : 1;
    }
}
