// Read-only backup of a ZTEX FX2 board's EEPROM (boot firmware) and MAC EEPROM
// (configuration data, serial number, MAC address).
// Usage: java -cp <FWLoader.jar>:. EepromBackup <outdir> [eepromBytes]
import java.io.*;
import ztex.*;

class EepromBackup {
    static byte[] readAll(Ztex1v1 z, boolean mac, int size) throws Exception {
        byte[] out = new byte[size];
        byte[] buf = new byte[256];
        for (int a = 0; a < size; a += 256) {
            int n = Math.min(256, size - a);
            if (mac) z.macEepromRead(a, buf, n); else z.eepromRead(a, buf, n);
            System.arraycopy(buf, 0, out, a, n);
        }
        return out;
    }

    static void save(File f, byte[] d) throws IOException {
        try (FileOutputStream o = new FileOutputStream(f)) { o.write(d); }
        System.out.println("wrote " + f + " (" + d.length + " bytes)");
    }

    public static void main(String[] args) throws Exception {
        File dir = new File(args[0]);
        int eepromSize = args.length > 1 ? Integer.parseInt(args[1]) : 65536;
        dir.mkdirs();

        ZtexScanBus1 bus = new ZtexScanBus1(ZtexDevice1.ztexVendorId, ZtexDevice1.ztexProductId, false, false, 1);
        if (bus.numberOfDevices() <= 0) { System.err.println("No devices found"); System.exit(1); }
        Ztex1v1 z = new Ztex1v1(bus.device(0));
        bus.unref();

        System.out.println("Device: " + z.dev().productString() + "  SN=" + z.dev().snString());
        System.out.println("EEPROM reports " + z.eepromState() + ", firmware bytes stored: " + z.eepromBytes);

        save(new File(dir, "eeprom.bin"), readAll(z, false, eepromSize));
        save(new File(dir, "mac-eeprom.bin"), readAll(z, true, 256));
        z.dispose();
    }
}
