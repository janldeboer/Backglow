import BackglowCore
import Foundation
import IOKit
import ORSSerial

struct SerialPortChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let vendorID: Int
    let productID: Int
    let serialNumber: String?

    var detail: String {
        String(format: "%04X:%04X", vendorID, productID)
    }

    var identity: USBDeviceIdentity {
        USBDeviceIdentity(vendorID: vendorID, productID: productID, serialNumber: serialNumber, path: id)
    }
}

struct USBPortDetails {
    let choice: SerialPortChoice
    let vendorName: String?
    let bcdDevice: Int?
    let locationID: Int?
    let deviceSpeed: Int?
}

/// Read-only enumeration. This never opens a serial port or toggles modem lines.
enum USBSerialPortDiscovery {
    static func available() -> [SerialPortChoice] {
        availableDetailed().map(\.choice)
    }

    static func availableDetailed() -> [USBPortDetails] {
        ORSSerialPortManager.shared().availablePorts.compactMap { port in
            guard port.path.hasPrefix("/dev/cu."),
                  let device = usbDeviceEntry(for: port.ioKitDevice) else {
                return nil
            }
            defer { IOObjectRelease(device) }
            guard let vendorID = directProperty("idVendor", on: device) as? NSNumber,
                  let productID = directProperty("idProduct", on: device) as? NSNumber else {
                return nil
            }
            let serialNumber = (directProperty("kUSBSerialNumberString", on: device)
                ?? directProperty("USB Serial Number", on: device)) as? String
            let productName = (directProperty("kUSBProductString", on: device)
                ?? directProperty("USB Product Name", on: device)) as? String
            let vendorName = (directProperty("kUSBVendorString", on: device)
                ?? directProperty("USB Vendor Name", on: device)) as? String
            let bcdDevice = (directProperty("bcdDevice", on: device) as? NSNumber)?.intValue
            let locationID = (directProperty("locationID", on: device) as? NSNumber)?.intValue
            let deviceSpeed = (directProperty("Device Speed", on: device) as? NSNumber)?.intValue
            let name = productName?.isEmpty == false ? productName! : port.name
            let choice = SerialPortChoice(
                id: port.path,
                name: name,
                vendorID: vendorID.intValue,
                productID: productID.intValue,
                serialNumber: serialNumber
            )
            return USBPortDetails(
                choice: choice,
                vendorName: vendorName,
                bcdDevice: bcdDevice,
                locationID: locationID,
                deviceSpeed: deviceSpeed
            )
        }
        .sorted { $0.choice.name.localizedStandardCompare($1.choice.name) == .orderedAscending }
    }

    /// Walks up the I/O Registry from the serial device to the nearest `IOUSBHostDevice`
    /// (or legacy `IOUSBDevice`), so properties come from this device and never bleed in from a parent hub.
    private static func usbDeviceEntry(for entry: io_object_t) -> io_registry_entry_t? {
        var current: io_registry_entry_t = entry
        IOObjectRetain(current)
        for _ in 0..<32 {
            if IOObjectConformsTo(current, "IOUSBHostDevice") != 0 ||
               IOObjectConformsTo(current, "IOUSBDevice") != 0 {
                return current
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard status == KERN_SUCCESS, parent != 0 else { return nil }
            current = parent
        }
        IOObjectRelease(current)
        return nil
    }

    private static func directProperty(_ key: String, on entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
