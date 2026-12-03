package android.os;
import java.util.concurrent.*; import java.util.*;
public class Handler {
  private static final ScheduledThreadPoolExecutor EX = new ScheduledThreadPoolExecutor(1, r -> { Thread t = new Thread(r, "fake-main"); t.setDaemon(true); return t; });
  private static final Map<Runnable, List<Future<?>>> PENDING = new IdentityHashMap<>();
  public boolean post(Runnable r){ EX.execute(r); return true; }
  public boolean postDelayed(Runnable r,long d){ Future<?> f = EX.schedule(r, d, TimeUnit.MILLISECONDS); synchronized(PENDING){ PENDING.computeIfAbsent(r, k -> new ArrayList<>()).add(f);} return true; }
  public void removeCallbacks(Runnable r){ synchronized(PENDING){ List<Future<?>> l = PENDING.remove(r); if(l!=null) for(Future<?> f: l) f.cancel(false);} }
}
