using System;
using System.Linq.Expressions;
public sealed class Probe {
    public readonly int Value;
    public Probe() { Value = 7; }
    public Probe(string s, int n) { Value = s.Length + n; }
    internal Probe(int n) { Value = n; }
    public delegate object Create(object[] args);
    static Create Make(params Type[] types) {
        var args = Expression.Parameter(typeof(object[]));
        var values = new Expression[types.Length];
        for (int i = 0; i < types.Length; ++i)
            values[i] = Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(i)), types[i]);
        var ctor = typeof(Probe).GetConstructor(System.Reflection.BindingFlags.Instance |
            System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic, null, types, null);
        return Expression.Lambda<Create>(Expression.New(ctor, values), args).Compile();
    }
    public static int Run() {
        var empty = Make();
        var pair = Make(typeof(string), typeof(int));
        var single = Make(typeof(int));
        GC.Collect();
        GC.WaitForPendingFinalizers();
        if (((Probe)empty(new object[0])).Value != 7) return 1;
        if (((Probe)pair(new object[]{"ab", 40})).Value != 42) return 2;
        if (((Probe)single(new object[]{11})).Value != 11) return 5;
        var args = Expression.Parameter(typeof(object[]));
        var ctor = typeof(Probe).GetConstructor(new[]{typeof(string), typeof(int)});
        var other = Expression.New(ctor,
            Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(1)), typeof(string)),
            Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(0)), typeof(int)));
        try {
            Expression.Lambda<Create>(other, args).Compile();
            return 4;
        } catch (ExecutionEngineException) {}
        try {
            Expression.Lambda<Create>(Expression.ArrayIndex(args, Expression.Constant(0)), args).Compile();
            return 3;
        } catch (ExecutionEngineException) { return 0; }
    }
}
