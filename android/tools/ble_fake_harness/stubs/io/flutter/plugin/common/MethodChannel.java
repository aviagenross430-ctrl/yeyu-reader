package io.flutter.plugin.common;
public class MethodChannel { public interface Result { void success(Object o); void error(String c,String m,Object d); void notImplemented(); } }
