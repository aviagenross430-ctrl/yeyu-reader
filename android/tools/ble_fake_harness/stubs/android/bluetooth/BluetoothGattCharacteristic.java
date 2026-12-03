package android.bluetooth;
import java.util.*;
public class BluetoothGattCharacteristic {
  public static final int PROPERTY_READ=2, PROPERTY_WRITE_NO_RESPONSE=4, PROPERTY_WRITE=8, PROPERTY_NOTIFY=16, PROPERTY_INDICATE=32;
  public static final int WRITE_TYPE_DEFAULT=2, WRITE_TYPE_NO_RESPONSE=1, WRITE_TYPE_SIGNED=4;
  private final UUID uuid; private final int props; private byte[] v; private int wt;
  public final Map<UUID, BluetoothGattDescriptor> descriptors = new HashMap<>();
  public BluetoothGattCharacteristic(UUID uuid, int props){ this.uuid=uuid; this.props=props; }
  public UUID getUuid(){return uuid;} public int getProperties(){return props;}
  public BluetoothGattDescriptor getDescriptor(UUID u){return descriptors.get(u);}
  @Deprecated public byte[] getValue(){return v;} @Deprecated public boolean setValue(byte[] x){v=x;return true;}
  @Deprecated public int getWriteType(){return wt;} public void setWriteType(int t){wt=t;}
}
