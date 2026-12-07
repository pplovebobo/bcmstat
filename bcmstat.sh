#!/usr/bin/env python3
# -*- coding: utf-8 -*-

################################################################################
#
#  Copyright (C) 2014 Neil MacLeod (bcmstat.sh@nmacleod.com)
#  Updated (C) 2025-2026 pplovebobo (https://github.com/pplovebobo/bcmstat)
#
#  This Program is free software; you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation; either version 2, or (at your option)
#  any later version.
#
#  This Program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with this program; if not, write to the Free Software
#  Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.
#
# Simple utility to monitor Raspberry Pi BCM283X+ SoC, network, CPU and memory statistics
#
# Usage:
#
#   ./bcmstat.sh xcd10
#
# Help available with -h.
#
# Default is to run at lowest possible priority (maximum niceness, +19),
# but this can mean slow responses. To ensure more timely responses, use N
# to run at default/normal priority (ie. don't re-nice), or M to run at
# maximum priority (and minimum niceness, -20).
#
# For full functionality on newer Raspberry Pi models, run with sudo:
#   sudo python bcmstat.sh
#
################################################################################
from __future__ import print_function
import os, sys, datetime, time, errno, subprocess, re, getpass
import platform, socket, hashlib

if sys.version_info >= (3, 0):
  import urllib.request as urllib2
else:
  import urllib2

GITHUB = "https://raw.githubusercontent.com/pplovebobo/bcmstat/master"
VERSION = "0.6.3"

VCGENCMD = None
VCDBGCMD = None
GPU_ALLOCATED_R = None
GPU_ALLOCATED_M = None
SUDO = ""
TCMAX = 0.0
TPMAX = 0.0
LIMIT_TEMP = True
COLOUR = False
SYSINFO = {}

DEFAULT_COLS_FILTER = ["UFT", "Vcore", "ARM", "Core", "H264", "TempCore", "TempPMIC", "IRQ", "RX", "TX",
                       "CPU", "CPUuser", "CPUnice", "CPUsys", "CPUidle", "CPUiowt", "CPUirq", "CPUs/irq", "CPUtotal",
                       "GPUfree", "MEMfree", "MEMdelta", "MEMaccum"]

EXTRA_COLS_FILTER = ["V3D", "ISP"]

# [USER:8][NEW:1][MEMSIZE:3][MANUFACTURER:4][PROCESSOR:4][TYPE:8][REV:4]
# NEW          23: will be 1 for the new scheme, 0 for the old scheme
# MEMSIZE      20: 0=256M 1=512M 2=1G
# MANUFACTURER 16: 0=SONY 1=EGOMAN 2=EMBEST 3=SONY JAPAN 4=EMBEST
# PROCESSOR    12: 0=2835 1=2836 2=2837, 3=2838
# TYPE         04: 0=MODELA 1=MODELB 2=MODELA+ 3=MODELB+ 4=Pi2 MODELB 5=ALPHA 6=CM 8=Pi3 9=Pi0 10=CM3 12=Pi0W
# REV          00: 0=REV0 1=REV1 2=REV2 3=REV3

#0  Unknown
#1  pi3rev1.0       = 1<<23 | 2<<20 | 2<<12 | 8<<4 | 0<<0   = 0xa02080
#2  pi3rev1.2       = 1<<23 | 2<<20 | 2<<12 | 8<<4 | 2<<0   = 0xa02082
#3  2837 pi2 rev1.1 = 1<<23 | 2<<20 | 2<<12 | 4<<4 | 1<<0   = 0xa02041
#4  2836 pi2        = 1<<23 | 2<<20 | 1<<12 | 4<<4 | 1<<0   = 0xa01041
#5  rev1.1 B+       = 1<<23 | 1<<20 | 0<<12 | 3<<4 | 0xf<<0 = 0x90003f
#6  pi0             = 1<<23 | 1<<20 | 0<<12 | 9<<4 | 0<<0   = 0x900090
#Extras:
#7  pi1rev2.0       = 1<<23 | 1<<20 | 0<<12 | 1<<4 | 2<<0   = 0x900012
#8  2837 pi2rev1.0  = 1<<23 | 2<<20 | 2<<12 | 4<<4 | 0<<0   = 0xa01040
#9  pi0 W           = 1<<23 | 1<<20 | 0<<12 | 9<<4 | 0<<0   = 0x9000c0
#10 2837 pi2rev1.2  = 1<<23 | 2<<20 | 2<<12 | 4<<4 | 0<<0   = 0xa02042

class RPIHardware():
  def __init__(self, rev_code = None):
    self.hardware_raw = {"rev_code": 0, "bits": "", "pcb": 0, "user": 0, "new": 0, "memsize": 0, "manufacturer": 0, "processor": 0, "type": 0, "rev": 0}
    self.hardware_fmt = {"bits": "", "pcb": "", "new": "", "memsize": "", "manufacturer": "", "processor": "", "type": "", "rev": ""}

    # Note: Memory sizes and processors updated to support current and future Raspberry Pi models
    self.memsizes = ["256MB", "512MB", "1GB", "2GB", "4GB", "8GB", "16GB", "32GB"]
    self.manufacturers = ["Sony UK", "Egoman", "Embest", "Sony Japan", "Embest", "Stadium", "Sony UK"]
    self.processors = ["2835", "2836", "2837", "2711", "2712", "2712"]
    self.models = ["Model A", "Model B", "Model A+", "Model B+", "Pi2 Model B", "Alpha", "CM1", "Unknown", 
                   "Pi3", "Pi0", "CM3", "Unknown", "Pi0 W", "Pi3 Model B+", "Pi3 Model A+", "Unknown", 
                   "CM3+", "Pi4 Model B", "Pi0 2W", "Pi400", "CM4", "CM4S", "Unknown", "Pi5 Model B", "CM5", "Pi500", "CM5 Lite"]
    self.pcbs = ["Unknown", "Pi3 Rev1.0", "Pi3 Rev1.2", "Pi2 2837 Rev1.1", "Pi2 2836", "Pi1 B+ Rev 1.1", 
                 "Pi0", "Pi1 B Rev2.0", "Pi2 (2837) Rev1.0", "Pi0 W", "Pi2 (2837) Rev1.2", "Pi3 B+", 
                 "Pi4 B Rev1.1", "Pi4 B Rev1.2", "Pi4 B Rev1.4", "Pi4 B Rev1.5", "Pi0 2W", "CM4 Rev1.0", 
                 "Pi400", "CM4S", "Pi5 B Rev1.0", "Pi500 Rev1.0", "CM5 Rev1.0", "CM5 Lite Rev1.0"]

    self.set_rev_code(rev_code)
#    self.dump()

  # Output a pretty format... based on some guesswork, not exhaustively tested
  def __str__(self):
    #[Pi#|CM] <Model X> Rev #.# (SoC #### with ###MB RAM) manufactured by XXXXXXXXXX
    pretty = []
    if self.hardware_fmt["type"].startswith("CM"):
      pretty.append(self.hardware_fmt["type"])
    elif self.hardware_fmt["type"].startswith("Pi"):
      pretty.append(self.hardware_fmt["type"])
    else:
      pretty.append("Pi1")
      pretty.append(self.hardware_fmt["type"])

    if self.hardware_raw["pcb"] == 7: #Pi1 B r2.0
      rev = "2.0"
    else:
      rev = "1.%d" % self.hardware_raw["rev"]

    pretty.append("rev %s," % rev)
    pretty.append("BCM%s SoC with %s RAM" % (self.hardware_fmt["processor"], self.hardware_fmt["memsize"]))
    pretty.append("by %s" % self.hardware_fmt["manufacturer"])

    return " ".join(pretty)

  def dump(self):
    print("%s\n%s" % (self.hardware_raw, self.hardware_fmt))

  def bin(self, s, len = 32):
    return ("%*s" % (len, self._bin(s))).replace(" ", "0")

  def _bin(self, s):
    return str(s) if s<=1 else self._bin(s>>1) + str(s&1)

  def getbits(self, bits, lsb, len=1):
    return (bits & (((2 ** len) - 1) << lsb)) >> lsb

  def readfile(self, infile, isbinary=False):
    try:
      if not isbinary:
        if os.path.exists(infile):
          with open(infile, 'r') as stream:
            return stream.read()[:-1].split("\n")
        else:
          return ""
      else:
        if os.path.exists(infile):
          with open(infile, 'rb') as stream:
            return stream.read()
        else:
          return [-1]
    except PermissionError:
      printerr("WARNING: Cannot read %s - permission denied" % infile)
      if not isbinary:
        return [""]
      else:
        return [-1]
    except Exception:
      if not isbinary:
        return [""]
      else:
        return [-1]

  def read_rev_code(self):
    for line in self.readfile("/proc/cpuinfo", ""):
      if line.startswith("Revision\t:"):
        return "0x%s" % line.split(" ")[1]
    else:
      revision = self.readfile("/proc/device-tree/system/linux,revision", isbinary=True)
      if len(revision) == 4:
        v = (ord(revision[0]) << 24) + (ord(revision[1]) << 16) + (ord(revision[2]) << 8) + (ord(revision[3]))
      else:
        v = 0
      return '{:08x}'.format(v)

  def set_rev_code(self, rev_code):
    if rev_code is None:
      rev_code = int(self.read_rev_code(), 16)

    b = self.bin(rev_code)

    self.hardware_raw["rev_code"] = rev_code
    self.hardware_raw["bits"] = "%s %s %s %s %s %s %s" % (b[0:8], b[8:9], b[9:12], b[12:16], b[16:20], b[20:28], b[28:32])
    self.hardware_raw["user"] = self.getbits(rev_code, 24, 8)
    self.hardware_raw["new"] = self.getbits(rev_code, 23, 1)
    self.hardware_raw["memsize"] = self.getbits(rev_code, 20, 3)
    self.hardware_raw["manufacturer"] = self.getbits(rev_code, 16, 4)
    self.hardware_raw["processor"] = self.getbits(rev_code, 12, 4)
    self.hardware_raw["type"] = self.getbits(rev_code, 4, 8)
    self.hardware_raw["rev"] = self.getbits(rev_code, 0, 4)

    #http://elinux.org/RPi_HardwareHistory#Board_Revision_History
    if self.hardware_raw["type"] == 0:
      if self.hardware_raw["rev"] in [0, 1, 2, 3]:
        self.hardware_raw["new"] = 0
        self.hardware_raw["memsize"] = 0
        self.hardware_raw["processor"] = 0
        self.hardware_raw["type"] = 1
        self.hardware_raw["rev"] = 1
      elif self.hardware_raw["rev"] in [4, 5, 6]:
        self.hardware_raw["new"] = 0
        self.hardware_raw["memsize"] = 0
        self.hardware_raw["processor"] = 0
        self.hardware_raw["type"] = 1
        self.hardware_raw["rev"] = 2
      elif self.hardware_raw["rev"] in [0xd, 0xe, 0xf]:
        self.hardware_raw["new"] = 1
        self.hardware_raw["memsize"] = 1
        self.hardware_raw["processor"] = 0
        self.hardware_raw["type"] = 1
        self.hardware_raw["rev"] = 2

    pcb_base = self.hardware_raw["new"] << 23 | self.hardware_raw["memsize"] << 20 | self.hardware_raw["processor"] << 12 | self.hardware_raw["type"] << 4 | self.hardware_raw["rev"] << 0

    if pcb_base == 0xa02080:
      pcb = 1
    elif pcb_base == 0xa02082:
      pcb = 2
    elif pcb_base == 0xa02041:
      pcb = 3
    elif pcb_base == 0xa01041:
      pcb = 4
    elif pcb_base == 0xa01040:
      pcb = 8
    elif pcb_base == 0x90003f:
      pcb = 5
    elif (pcb_base & 0xfffff0) == 0x900090:
      pcb = 6
    elif pcb_base == 0x900012:
      pcb = 7
    elif (pcb_base & 0xfffff0) == 0x9000c0:
      pcb = 9
    elif (pcb_base & 0xfffff0) in [0xa22080, 0xa32082]:
      pcb = 3
    elif pcb_base == 0xa02042:
      pcb = 10
    elif pcb_base == 0xa020d0:
      pcb = 11
    elif (pcb_base & 0xfffff0) in [0xa03111, 0xa03112, 0xa03114, 0xa03115]:  # Pi4 variants
      pcb = 12  # Pi4 B Rev1.1
      if (pcb_base & 0xf) == 2:
        pcb = 13  # Pi4 B Rev1.2
      elif (pcb_base & 0xf) == 4:
        pcb = 14  # Pi4 B Rev1.4
      elif (pcb_base & 0xf) == 5:
        pcb = 15  # Pi4 B Rev1.5
    elif (pcb_base & 0xfffff0) == 0x902120:  # Pi0 2W
      pcb = 16
    elif (pcb_base & 0xfffff0) in [0xa03140, 0xa03141]:  # CM4
      pcb = 17
    elif pcb_base == 0xc03130:  # Pi400
      pcb = 18
    elif pcb_base == 0xd03140:  # CM4S
      pcb = 19
    elif (pcb_base & 0xfffff0) in [0xc04170, 0xd04170]:  # Pi5
      pcb = 20
    elif self.hardware_raw["new"] == 1 and self.hardware_raw["processor"] == 4 and self.hardware_raw["type"] == 0x18:  # Compute Module 5
      pcb = 22
    elif self.hardware_raw["new"] == 1 and self.hardware_raw["processor"] == 4 and self.hardware_raw["type"] == 0x19:  # Raspberry Pi 500 family
      pcb = 21
    elif self.hardware_raw["new"] == 1 and self.hardware_raw["processor"] == 4 and self.hardware_raw["type"] == 0x1a:  # Compute Module 5 Lite
      pcb = 23
    else:
      pcb = 0
    self.hardware_raw["pcb"] = pcb

    self.hardware_fmt = {"pcb": "Unknown", "bits": "", "new": "", "memsize": "", "manufacturer": "Unknown", "processor": "Unknown", "type": "Unknown", "rev": ""}

    self.hardware_fmt["bits"] = self.hardware_raw["bits"]

    self.hardware_fmt["new"] = ["No", "Yes"][self.hardware_raw["new"]]
    self.hardware_fmt["memsize"] = self.memsizes[self.hardware_raw["memsize"]]

    if 0 <= self.hardware_raw["manufacturer"] < len(self.manufacturers):
      self.hardware_fmt["manufacturer"] = self.manufacturers[self.hardware_raw["manufacturer"]]

    self.hardware_fmt["processor"] = self.processors[self.hardware_raw["processor"]]

    if 0 <= self.hardware_raw["type"] < len(self.models):
      self.hardware_fmt["type"] = self.models[self.hardware_raw["type"]]

    self.hardware_fmt["rev"] = "Rev%d" % self.hardware_raw["rev"]

    if 0 <= self.hardware_raw["pcb"] < len(self.pcbs):
      self.hardware_fmt["pcb"] = self.pcbs[self.hardware_raw["pcb"]]

  def GetPiModel(self):
    if self.hardware_raw["processor"] == 0:
      return "RPi1"
    elif self.hardware_raw["processor"] == 1:
      return "RPi2"
    elif self.hardware_raw["processor"] == 2:
      return "RPi3"
    elif self.hardware_raw["processor"] == 3:
      return "RPi4"
    elif self.hardware_raw["processor"] == 4:
      return "RPi5"
    elif self.hardware_raw["processor"] == 5:
      return "RPi5+"
    else:
      return "RPiUnknown"

  def GetBoardPCB(self):
    return self.hardware_fmt["pcb"]

  def GetMemSize(self):
    return self.hardware_fmt["memsize"]

  def GetManufacturer(self):
    return self.hardware_fmt["manufacturer"]

  def GetProcessor(self):
    return self.hardware_fmt["processor"]

  def GetType(self):
    return self.hardware_fmt["type"]

  def GetRev(self):
    return self.hardware_fmt["rev"]

  # https://www.raspberrypi.org/forums/viewtopic.php?f=63&t=147781&start=50#p972790
  def GetThresholdValues(self, storage, filter, withclear):
    keys = ["under-voltage", "arm-capped", "throttled"]

    # If withclear is supported, clear persistent bits after querying (value is "since last query")
    # The alternative value is "since boot". Always use "since boot" on first query.
    if withclear and storage[1][0] != 0:
      value = int(vcgencmd("get_throttled 0x7"), 16)
    else:
      value = int(vcgencmd("get_throttled"), 16)

    storage[2] = storage[1]
    storage[1] = (time.time(), {keys[0]: (self.getbits(value, 0, 1), self.getbits(value, 16, 1)),
                                keys[1]: (self.getbits(value, 1, 1), self.getbits(value, 17, 1)),
                                keys[2]: (self.getbits(value, 2, 1), self.getbits(value, 18, 1))})

    if storage[2][0] != 0:
      s0 = storage[0]
      s1 = storage[1]
      s2 = storage[2]
      dTime = s1[0] - s2[0]
      dTime = 1 if dTime <= 0 else dTime
      threshold = {}
      for k in keys:
        now = s1[1][k][0]
        occ = s1[1][k][1]
        prev = s0[1][k][1] if s0[0] != 0 else 0
        prev |= s2[1][k][1]
        # If an event isn't currently active but an event has occurred since the last query
        # then report it as active since the previous query
        if withclear and now == 0 and occ == 1:
          now = 1
        # Persist occurred status across queries
        threshold[k] = (now, occ | prev)
      storage[0] = (dTime, threshold)

# Primitives
def printn(text):
  print(text, file=sys.stdout, end="")
  sys.stdout.flush()

def printout(msg, newLine=True):
  sys.stdout.write(msg)
  if newLine: sys.stdout.write("\n")
  sys.stdout.flush()

def printerr(msg, newLine=True):
  sys.stderr.write(msg)
  if newLine: sys.stderr.write("\n")
  sys.stderr.flush()

def runcommand(command, ignore_error=False):
  try:
    # Prefer list argv when given; otherwise split on whitespace only.
    # Never use shell=True — avoids injection if callers pass untrusted text.
    cmd = command if isinstance(command, (list, tuple)) else command.split()
    if sys.version_info >= (3, 0):
      return subprocess.check_output(cmd, stderr=subprocess.STDOUT).decode("utf-8")[:-1]
    else:
      return subprocess.check_output(cmd, stderr=subprocess.STDOUT)[:-1]
  except subprocess.CalledProcessError as e:
    if ignore_error:
      return None
    else:
      # Check if it's a permission error
      if "Permission denied" in str(e.output) or e.returncode == 126:
        printerr("ERROR: Permission denied. Please run with sudo:")
        printerr("sudo python %s" % " ".join(sys.argv))
        sys.exit(1)
      raise
  except Exception as e:
    if ignore_error:
      return None
    else:
      # Check for common permission-related errors
      if "Permission denied" in str(e):
        printerr("ERROR: Permission denied. Please run with sudo:")
        printerr("sudo python %s" % " ".join(sys.argv))
        sys.exit(1)
      raise

def test_vcgencmd_access():
  """Test if vcgencmd is accessible with current permissions"""
  global VCGENCMD
  try:
    if VCGENCMD:
      # Try a simple vcgencmd command to test access
      runcommand("%s version" % VCGENCMD)
      return True
  except:
    return False
  return False

def check_permissions():
  """Check if the script has necessary permissions and provide helpful messages"""
  current_user = getpass.getuser()
  
  # Check if running as root
  if current_user == "root":
    return True
    
  # Check if user is in video group (common requirement for GPU access)
  try:
    import grp
    video_group = grp.getgrnam('video')
    if current_user in video_group.gr_mem:
      return True
  except:
    pass
    
  # If we reach here, suggest running with sudo
  printerr("NOTICE: For optimal functionality, this script should be run with elevated privileges.")
  printerr("If you encounter permission errors, please run:")
  printerr("sudo python %s" % " ".join(sys.argv))
  printerr("")
  
  return False

def find_vcgencmd_vcdbg():
  global VCGENCMD, VCDBGCMD, VCGENCMD_GET_MEM

  for file in [runcommand("which vcgencmd", ignore_error=True), "/usr/bin/vcgencmd", "/opt/vc/bin/vcgencmd"]:
    if file and os.path.exists(file) and os.path.isfile(file) and os.access(file, os.X_OK):
      VCGENCMD = file
      break

  for file in [runcommand("which vcdbg", ignore_error=True), "/usr/bin/vcgdbg", "/opt/vc/bin/vcdbg"]:
    if file and os.path.exists(file) and os.path.isfile(file) and os.access(file, os.X_OK):
      VCDBGCMD = file
      break

  # Check if vcgencmd is accessible and has required permissions
  if VCGENCMD and not test_vcgencmd_access():
    printerr("WARNING: vcgencmd found but insufficient permissions.")
    printerr("For full functionality, please run with sudo:")
    printerr("sudo python %s" % " ".join(sys.argv))

  # Determine if we have reloc/malloc get_mem capability
  VCGENCMD_GET_MEM = False
  if VCGENCMD:
    try:
      if vcgencmd("get_mem reloc_total") != "0M" or vcgencmd("get_mem reloc") != "0M":
        VCGENCMD_GET_MEM = True
    except:
      pass

def vcgencmd(args, split=True):
  global VCGENCMD
  try:
    arg_list = args if isinstance(args, (list, tuple)) else args.split()
    cmd = [VCGENCMD] + list(arg_list)
    if split:
      return grep("", runcommand(cmd), 1, split_char="=")
    else:
      return runcommand(cmd)
  except Exception as e:
    if "Permission denied" in str(e):
      printerr("ERROR: Cannot access GPU. Please run with sudo:")
      printerr("sudo python %s" % " ".join(sys.argv))
      sys.exit(1)
    raise

def vcgencmd_items(args, isInt=False):
  d = {}
  for l in [x.split("=") for x in vcgencmd(args, split=False).split("\n")]:
    if not isInt:
      d[l[0]] = l[1]
    elif l[1][:2] == "0x":
      d[l[0]] = int(l[1], 16)
    else:
      d[l[0]] = int(l[1])

  return d

def vcdbg(args):
  global VCDBGCMD, SUDO
  try:
    arg_list = args if isinstance(args, (list, tuple)) else args.split()
    cmd = ([SUDO.strip()] if SUDO else []) + [VCDBGCMD] + list(arg_list)
    return runcommand(cmd)
  except Exception as e:
    if "Permission denied" in str(e):
      printerr("ERROR: Cannot access GPU debug interface. Please run with sudo:")
      printerr("sudo python %s" % " ".join(sys.argv))
      sys.exit(1)
    raise

def readfile(infile, defaultval=""):
  try:
    if os.path.exists(infile):
      with open(infile, 'r') as stream:
          return stream.read()[:-1]
    else:
      return defaultval
  except PermissionError:
    printerr("WARNING: Cannot read %s - permission denied" % infile)
    printerr("For full functionality, please run with sudo:")
    printerr("sudo python %s" % " ".join(sys.argv))
    return defaultval
  except Exception:
    return defaultval

def grep(match_string, input_string, field=None, head=None, tail=None, split_char=" ", case_sensitive=True, defaultvalue=None):

  re_flags = 0 if case_sensitive else re.IGNORECASE

  lines = []

  for line in [x for x in input_string.split("\n") if re.search(match_string, x, flags=re_flags)]:
    aline = re.sub("%s+" % split_char, split_char, line.strip()).split(split_char)
    if field is not None:
      if len(aline) > field:
        lines.append(aline[field])
    else:
      lines.append(split_char.join(aline))

    # Don't process any more lines than we absolutely have to
    if head and not tail and len(lines) >= head:
      break

  if head: lines = lines[:head]
  if tail: lines = lines[-tail:]

  if defaultvalue and lines == []:
    return defaultvalue
  else:
    return "\n".join(lines)

# grep -v - return everything but the match string
def grepv(match_string, input_string, field=None, head=None, tail=None, split_char=" ", case_sensitive=False):
  return grep(r"^((?!%s).)*$" % match_string, input_string, field, head, tail, split_char, case_sensitive)

def tobytes(value):
  if value[-1:] == "M":
    return int(float(value[:-1]) * 1048576) # 1024*1024
  elif value[-1:] == "K":
    return int(float(value[:-1]) * 1024)
  else:
    return int(value)

def colourise(display, nformat, green, yellow, red, withcomma, compare=None, addSign=False):
  global COLOUR

  cnum = format(display, ",d") if withcomma else display
  if addSign and display > 0:
    cnum = "+%s" % cnum
  number = compare if compare is not None else display

  if COLOUR:
    if red > green:
      if number >= red:
        return "%s%s%s" % ("\033[0;31m", nformat % cnum, "\033[0m")
      elif yellow is not None and number >= yellow:
        return "%s%s%s" % ("\033[0;33m", nformat % cnum, "\033[0m")
      elif number >= green:
        return "%s%s%s" % ("\033[0;32m", nformat % cnum, "\033[0m")
    else:
      if number <= red:
        return "%s%s%s" % ("\033[0;31m", nformat % cnum, "\033[0m")
      elif yellow is not None and number <= yellow:
        return "%s%s%s" % ("\033[0;33m", nformat % cnum, "\033[0m")
      elif number <= green:
        return "%s%s%s" % ("\033[0;32m", nformat % cnum, "\033[0m")

  return nformat % cnum

def getIRQ(storage, filter, sysinfo):
  storage[2] = storage[1]

  nproc = sysinfo["nproc"]
  irq = 0
  for line in grep(":", readfile("/proc/interrupts")).split("\n"):
    fields = line.split(" ")
    if fields[0] == "FIQ:":
      continue
    if fields[0] == "Err:":
      break
    for n in range(1, nproc + 1):
      irq += int(fields[n])

  storage[1] = (time.time(), irq)

  if storage[2][0] != 0:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime
    storage[0] = (dTime, [int((int(s1[1]) - int(s2[1]))/dTime)])

def minmax(min, max, value):
  if value < min:
    return min
  elif value > max:
    return max
  else:
    return value

def getDefaultInterface():
  interfaces = grep("^[ ]*.*:", readfile("/proc/net/dev"))
  for interface in [i for i in interfaces.split("\n")]:
    name = interface.split(":")[0]
    if name.startswith("eth") or name.startswith("enxb827eb"):
      return name

  return "wlan0"

# Collect processor stats once per loop, so that consistent stats are
# used when calculating total system load and individual core loads
def getProcStats(storage, filter):
  storage[2] = storage[1]

  cores = {}
  for core in grep("^cpu[0-9]*", readfile("/proc/stat")).split("\n"):
    items = core.split(" ")
    jiffies = []
    for jiffy in items[1:]:
      jiffies.append(int(jiffy))
    cores[items[0]] = jiffies
  storage[1] = (time.time(), cores)

  if storage[2][0] != 0:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime

    cores = {}
    for core in s1[1]:
      if core in s2[1]:
        jiffies = []
        for i in range(0, 10):
          jiffies.append((int(s1[1][core][i]) - int(s2[1][core][i])) / dTime)
        cores[core] = jiffies
    storage[0] = (dTime, cores)

# Total system load
def getCPULoad(storage, filter, proc, sysinfo):
  if proc[2][0] != 0:
    dTime = proc[0][0]
    core = proc[0][1]["cpu"]
    nproc = sysinfo["nproc"]
    c = []
    for i in range(0, 10):
      c.append(minmax(0, 100, (core[i] / nproc)))
    storage[0] = (dTime, [c[0], c[1], c[2], c[3], c[4], c[5], c[6], 100 - c[3]])

# Simple View of Total system load (combines hardware interrupts, software interrupts, and I/O waits into sys; removes idle)
def getSimpleCPULoad(storage, filter, proc, sysinfo):
  if proc[2][0] != 0:
    dTime = proc[0][0]
    core = proc[0][1]["cpu"]
    nproc = sysinfo["nproc"]
    c = []
    for i in range(0, 10):
      c.append(minmax(0, 100, (core[i] / nproc)))
    storage[0] = (dTime, [c[0], c[1], c[2] + c[4] + c[5] + c[6], 100 - c[3]])

# Individual core loads
def getCoreStats(storage, filter, proc):
  if "CPU" in filter:
    if proc[2][0] != 0:
      dTime = proc[0][0]
      load = []
      for core in sorted(proc[0][1]):
        if core == "cpu": continue
        load.append((core, 100 - minmax(0, 100, proc[0][1][core][3])))
      storage[0] = (dTime, load)

def getNetwork(storage, filter, interface):
  storage[2] = storage[1]
  storage[1] = (time.time(), grep("^[ ]*%s:" % interface, readfile("/proc/net/dev")))

  if storage[2][0] != 0:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime

    n1 = s1[1].split(" ")
    n2 = s2[1].split(" ")
    pRX = int(n2[1])
    cRX = int(n1[1])
    pTX = int(n2[9])
    cTX = int(n1[9])
    cRX = cRX + 4294967295 if cRX < pRX else cRX
    cTX = cTX + 4294967295 if cTX < pTX else cTX
    dRX = cRX - pRX
    dTX = cTX - pTX
    storage[0] = (dTime, [int(dRX/dTime), int(dTX/dTime), dRX, dTX])

def getBCM283X(storage, filter, STATS_WITH_VOLTS, STATS_WITH_PMIC_TEMP):
  global TCMAX, LIMIT_TEMP, TPMAX
  #Grab temp - ignore temps of 85C as this seems to be an occasional aberration in the reading
  
  if "TempCore" in filter:
    tCore = float(readfile("/sys/class/thermal/thermal_zone0/temp"))
    tCore = 0 if tCore < 0 else tCore
    if LIMIT_TEMP:
      TCMAX = tCore if (tCore > TCMAX and tCore < 85000) else TCMAX
    else:
      TCMAX = tCore if tCore > TCMAX else TCMAX
  else:
    tCore = None
    TCMAX = None

  if STATS_WITH_PMIC_TEMP and "TempPMIC" in filter:
    tPMIC = vcgencmd("measure_temp pmic", split=False)
    if tPMIC.find("error") != -1:
      tPMIC = None
      tPMIC_MAX = None
    else:
      tPMIC = float(tPMIC.split("=")[1].replace("'C",""))
      TPMAX = tPMIC if tPMIC > TPMAX else TPMAX
  else:
    tPMIC = None
    tPMIC_MAX = None

  if STATS_WITH_VOLTS and "Vcore" in filter:
    volts = vcgencmd("measure_volts core")
    if volts and (len(volts) - volts.find(".")) < 5:
      volts = "%s00" % volts[:-1]
    else:
      volts = volts[:-1]
  else:
    volts = ""

  farm = int(vcgencmd("measure_clock arm")) + 500000 if "ARM" in filter else 0
  fcore = int(vcgencmd("measure_clock core")) + 500000 if "Core" in filter else 0
  fh264 = int(vcgencmd("measure_clock h264")) + 500000 if "H264" in filter else 0
  fv3d = int(vcgencmd("measure_clock v3d")) + 500000 if "V3D" in filter else 0
  fisp = int(vcgencmd("measure_clock isp")) + 500000 if "ISP" in filter else 0

  storage[2] = storage[1]
  storage[1] = (time.time(),
                [farm,
                 fcore,
                 fh264,
                 fv3d,
                 fisp,
                 tCore, TCMAX,
                 tPMIC, TPMAX,
                 volts])

  if storage[2][0] != 0:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime
    storage[0] = (dTime, s1[1])

def getMemory(storage, filter, include_swap):
  # /proc/meminfo reports values in kB. MemAvailable is the best estimate
  # of memory that can be allocated without swapping; fall back to the
  # traditional cache/buffer estimate on older kernels.
  values = {}
  for line in readfile("/proc/meminfo").split("\n"):
    match = re.match(r"^([A-Za-z_]+):\s+(\d+)", line)
    if match:
      values[match.group(1)] = int(match.group(2))

  MEMTOTAL = values.get("MemTotal", 0)
  if "MemAvailable" in values:
    MEMFREE = values["MemAvailable"]
  else:
    MEMFREE = sum(values.get(key, 0) for key in ["MemFree", "Buffers", "Cached", "SReclaimable"])

  SWAPTOTAL = values.get("SwapTotal", 0) if include_swap else 0
  SWAPFREE = values.get("SwapFree", 0) if include_swap else 0
  MEMTOTAL += SWAPTOTAL
  MEMFREE = min(MEMTOTAL, MEMFREE + SWAPFREE)

  MEMUSED = ((float(MEMTOTAL - MEMFREE) / float(MEMTOTAL)) * 100) if MEMTOTAL else 0.0
  SWAPUSED = ((1 - (float(SWAPFREE) / float(SWAPTOTAL))) * 100) if SWAPTOTAL else None

  storage[2] = storage[1]
  storage[1] = (time.time(), [MEMTOTAL, MEMFREE, MEMUSED, SWAPUSED])

  if storage[2][0] != 0:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime
    storage[0] = (dTime, [s1[1][0], s1[1][1], s1[1][2], s1[1][2] - s2[1][2], s1[1][3]])

def getGPUMem(storage, filter, STATS_GPU_R, STATS_GPU_M):
  global GPU_ALLOCATED_R, GPU_ALLOCATED_M, VCGENCMD_GET_MEM

  if VCGENCMD_GET_MEM:
    if not GPU_ALLOCATED_R:
      GPU_ALLOCATED_R = tobytes(vcgencmd("get_mem reloc_total"))
      GPU_ALLOCATED_M = tobytes(vcgencmd("get_mem malloc_total"))
    freemem_r = vcgencmd("get_mem reloc") if STATS_GPU_R else ""
    freemem_m = vcgencmd("get_mem malloc") if STATS_GPU_M else ""
  else:
    vcgencmd("cache_flush")

    # Get gpu memory data. We only need to process a few lines near the top so
    # ignore individual memory block details by truncating data to 512 bytes.
    gpudata = vcdbg("reloc")[:512]

    if not GPU_ALLOCATED_R:
      GPU_ALLOCATED_R = tobytes(grep("total space allocated", gpudata, 4, head=1)[:-1])
      GPU_ALLOCATED_M = 0

    freemem_r = grep("free memory in", gpudata, 0, head=1)
    freemem_m = ""

  data = {}
  if STATS_GPU_R:
    if freemem_r == "":
      freemem_r = "???"
      bfreemem_r = 0
      percent_free_r = 0
    else:
      bfreemem_r = tobytes(freemem_r)
      percent_free_r = (float(bfreemem_r)/float(GPU_ALLOCATED_R))*100
    data["reloc"] = [freemem_r, bfreemem_r, int(percent_free_r), GPU_ALLOCATED_R]

  if STATS_GPU_M:
    if freemem_m == "":
      freemem_m = "???"
      bfreemem_m = 0
      percent_free_m = 0
    else:
      bfreemem_m = tobytes(freemem_m)
      percent_free_m = (float(bfreemem_m)/float(GPU_ALLOCATED_M))*100
    data["malloc"] = [freemem_m, bfreemem_m, int(percent_free_m), GPU_ALLOCATED_M]

  storage[2] = storage[1]
  storage[1] = (time.time(), data)

  if storage[2][0] != 0:
    storage[0] = (storage[1][0] - storage[2][0], data)

def getMemDeltas(storage, filter, MEM, GPU):
  storage[2] = storage[1]
  storage[1] = (time.time(), MEM[1], GPU[1])

  if storage[2][0] == 0:
    storage[0] = (0, (0, 0, 0, 0))
  else:
    s1 = storage[1]
    s2 = storage[2]
    dTime = s1[0] - s2[0]
    dTime = 1 if dTime <= 0 else dTime
    dMem = s1[1][1][1] - s2[1][1][1]

    # GPU reloc statistics are optional on newer firmware and may be
    # unavailable (or not yet sampled). Do not let that break RAM deltas.
    gpu_now = s1[2][1] if len(s1[2]) > 1 and isinstance(s1[2][1], dict) else {}
    gpu_prev = s2[2][1] if len(s2[2]) > 1 and isinstance(s2[2][1], dict) else {}
    reloc_now = gpu_now.get("reloc")
    reloc_prev = gpu_prev.get("reloc")
    dGPU = reloc_now[1] - reloc_prev[1] if reloc_now and reloc_prev else 0
    storage[0] = (dTime, (dMem, dGPU, storage[0][1][2] + dMem, storage[0][1][3] + dGPU))

def ceildiv(a, b):
  return -(-a // b)

def MHz(value, fwidth, cwidth):
  return ("%*dMHz" % (fwidth, value)).center(cwidth)

def MaxSDRAMVolts():
  vRAM = "1.2000V"
  for item in ["sdram_p", "sdram_c", "sdram_i"]:
    item_v = vcgencmd("measure_volts %s" % item)
    if item_v and (len(item_v) - item_v.find(".")) < 5:
      item_v = "%s00V" % item_v[:-1]
    vRAM = item_v if item_v and item_v > vRAM else vRAM
  return vRAM

# Calculate offset from voltage, allowing for 50mV of variance
def MaxSDRAMOffset():
  return (int(MaxSDRAMVolts()[:-1].replace(".", "")) - 12000 + 50) / 250

def getsysinfo(HARDWARE):

  sysinfo = {}

  RPI_MODEL = HARDWARE.GetPiModel() # RPi1, RPi2, RPi3 etc.

  VCG_INT = vcgencmd_items("get_config int", isInt=True)

  CORE_DEFAULT_IDLE = CORE_DEFAULT_BUSY = 250
  H264_DEFAULT_IDLE = H264_DEFAULT_BUSY = 250
  V3D_DEFAULT_IDLE = V3D_DEFAULT_BUSY = 250
  ISP_DEFAULT_IDLE = ISP_DEFAULT_BUSY = 250

  if VCG_INT.get("disable_auto_turbo", 0) == 0:
    CORE_DEFAULT_BUSY += 50
    H264_DEFAULT_BUSY += 50

  if RPI_MODEL == "RPi1":
    ARM_DEFAULT_IDLE = 700
    SDRAM_DEFAULT = 400
  elif RPI_MODEL == "RPi2":
    ARM_DEFAULT_IDLE = 600
    SDRAM_DEFAULT = 450
  elif RPI_MODEL == "RPi3":
    ARM_DEFAULT_IDLE = 600
    SDRAM_DEFAULT = 450
  elif RPI_MODEL == "RPi4":
    ARM_DEFAULT_IDLE = 600
    SDRAM_DEFAULT = 3200
  elif RPI_MODEL == "RPi5":
    ARM_DEFAULT_IDLE = 800
    SDRAM_DEFAULT = 4267
  elif RPI_MODEL == "RPi5+":
    ARM_DEFAULT_IDLE = 800
    SDRAM_DEFAULT = 4267
  else:
    ARM_DEFAULT_IDLE = 600
    SDRAM_DEFAULT = 450

  sysinfo["hardware"]   = HARDWARE
  sysinfo["model"]      = RPI_MODEL
  sysinfo["nproc"]      = len(grep("^processor", readfile("/proc/cpuinfo")).split("\n"))

  # Kernel 4.8+ doesn't create cpufreq sysfs when force_turbo=1, in which case
  # min/max frequencies will both be the same as current
  if os.path.exists("/sys/devices/system/cpu/cpu0/cpufreq"):
    sysinfo["arm_min"] = int(int(readfile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq"))/1000)
    sysinfo["arm_max"] = int(int(readfile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"))/1000)
  else:
    sysinfo["arm_min"] = int((int(vcgencmd("measure_clock arm")) + 500000) / 1e6)
    sysinfo["arm_max"] = sysinfo["arm_min"]

  if "sdram_freq" not in VCG_INT:
    VCG_INT["sdram_freq"] = int(int(vcgencmd("measure_clock pllh"))/1e6)

  sysinfo["core_max"]   = VCG_INT.get("core_freq", VCG_INT.get("gpu_freq", CORE_DEFAULT_BUSY))
  sysinfo["h264_max"]   = VCG_INT.get("h264_freq", VCG_INT.get("gpu_freq", H264_DEFAULT_BUSY))
  sysinfo["v3d_max"]   = VCG_INT.get("v3d_freq", VCG_INT.get("gpu_freq", V3D_DEFAULT_BUSY))
  sysinfo["isp_max"]   = VCG_INT.get("isp_freq", VCG_INT.get("gpu_freq", ISP_DEFAULT_BUSY))
  sysinfo["sdram_max"]  = VCG_INT.get("sdram_freq", SDRAM_DEFAULT)
  sysinfo["arm_volt"]   = VCG_INT.get("over_voltage", 0)
  sysinfo["sdram_volt"] = MaxSDRAMOffset()
  sysinfo["temp_limit"] = VCG_INT.get("temp_limit", 85)
  sysinfo["force_turbo"]= (VCG_INT.get("force_turbo", 0) != 0)

  if sysinfo["force_turbo"]:
    core_min = sysinfo["core_max"]
    h264_min = sysinfo["h264_max"]
    v3d_min = sysinfo["v3d_max"]
    isp_min = sysinfo["isp_max"]
  else:
    core_min = CORE_DEFAULT_IDLE
    h264_min = H264_DEFAULT_IDLE
    v3d_min = V3D_DEFAULT_IDLE
    isp_min = ISP_DEFAULT_IDLE
    core_min = sysinfo["core_max"] if sysinfo["core_max"] < core_min else core_min
    h264_min = sysinfo["h264_max"] if sysinfo["h264_max"] < h264_min else h264_min
    v3d_min = sysinfo["v3d_max"] if sysinfo["v3d_max"] < v3d_min else v3d_min
    isp_min = sysinfo["isp_max"] if sysinfo["isp_max"] < isp_min else isp_min

  sysinfo["core_min"] = core_min
  sysinfo["h264_min"] = h264_min
  sysinfo["v3d_min"] = v3d_min
  sysinfo["isp_min"] = isp_min

  # Calculate thresholds for green/yellow/red colour
  arm_min = sysinfo["arm_min"] - 10
  arm_max = sysinfo["arm_max"] - 5 if sysinfo["arm_max"] > ARM_DEFAULT_IDLE else 1e6

  core_min = sysinfo["core_min"] - 10
  core_max = sysinfo["core_max"] - 5 if sysinfo["core_max"] > CORE_DEFAULT_IDLE else 1e6

  h264_min = sysinfo["h264_min"] - 10
  h264_max = sysinfo["h264_max"] - 5 if sysinfo["h264_max"] > H264_DEFAULT_IDLE else 1e6

  v3d_min = sysinfo["v3d_min"] - 10
  v3d_max = sysinfo["v3d_max"] - 5 if sysinfo["v3d_max"] > V3D_DEFAULT_IDLE else 1e6

  isp_min = sysinfo["isp_min"] - 10
  isp_max = sysinfo["isp_max"] - 5 if sysinfo["isp_max"] > ISP_DEFAULT_IDLE else 1e6

  limits = {}
  limits["arm"] = (arm_min, arm_max)
  limits["core"] = (core_min, core_max)
  limits["h264"] = (h264_min, h264_max)
  limits["v3d"] = (v3d_min, v3d_max)
  limits["isp"] = (isp_min, isp_max)
  sysinfo["limits"] = limits

  return sysinfo

def ShowConfig(nice_value, priority_desc, sysinfo, args):
  global VCGENCMD, VERSION

  BOOTED = datetime.datetime.fromtimestamp(int(grep("btime", readfile("/proc/stat"), 1))).strftime('%c')

  MEM_ARM = int(vcgencmd("get_mem arm")[:-1])
  MEM_GPU = int(vcgencmd("get_mem gpu")[:-1])
  MEM_MAX = MEM_ARM + MEM_GPU

  SWAP_TOTAL = int(grep("SwapTotal", readfile("/proc/meminfo"), field=1, defaultvalue="0"))

  VCG_INT    = vcgencmd_items("get_config int", isInt=False)

  NPROC      = sysinfo["nproc"]
  ARM_MIN    = sysinfo["arm_min"]
  ARM_MAX    = sysinfo["arm_max"]
  CORE_MIN   = sysinfo["core_min"]
  CORE_MAX   = sysinfo["core_max"]
  H264_MAX   = sysinfo["h264_max"]
  SDRAM_MAX  = sysinfo["sdram_max"]
  ARM_VOLT   = sysinfo["arm_volt"]
  SDRAM_VOLT = sysinfo["sdram_volt"]
  TEMP_LIMIT = sysinfo["temp_limit"]
  FORCE_TURBO= sysinfo["force_turbo"]
  vCore      = vcgencmd("measure_volts core")
  vRAM       = MaxSDRAMVolts()

  GOV        = readfile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "undefined")

  FIRMWARE   = ", ".join(grepv("Copyright", vcgencmd("version", split=False)).replace(", ","").split("\n")).replace(" ,",",")

  OTHER_VARS = ["temp_limit=%d" % TEMP_LIMIT]
  for item in ["force_turbo", "initial_turbo", "disable_auto_turbo", "avoid_pwm_pll",
               "hdmi_force_hotplug", "hdmi_force_edid_audio", "no_hdmi_resample",
               "disable_pvt", "sdram_schmoo"]:
    if item in VCG_INT:
      OTHER_VARS.append("%s=%s" % (item, VCG_INT[item]))

  CODECS = []
  for codec in ["H264", "H263", "WVC1", "MPG4", "MPG2", "VP8", "VP6", "VORB", "THRA", "MJPG", "FLAC", "PCM"]:
    if vcgencmd("codec_enabled %s" % codec) == "enabled":
      CODECS.append(codec)
  CODECS = CODECS if CODECS else ["none"]

  nv = "%s%d" % ("+" if nice_value > 0 else "", nice_value)

  SWAP_MEM = "" if SWAP_TOTAL == 0 else " plus %dMB Swap" % int(ceildiv(SWAP_TOTAL, 1024))
  ARM_ARCH = grep("^model name", readfile("/proc/cpuinfo"), field=2, head=1)[0:5]
  print("  Config: v%s, args \"%s\", priority %s (%s)" % (VERSION, " ".join(args), priority_desc, nv))
  print("   Board: %d x %s core%s available, %s governor (%s)" %  (NPROC, ARM_ARCH, "s"[NPROC==1:], GOV, sysinfo["hardware"]))
  print("  Memory: %sMB (split %sMB ARM, %sMB GPU)%s" % (MEM_MAX, MEM_ARM, MEM_GPU, SWAP_MEM))
  print("HW Block: | %s | %s | %s | %s |" % ("ARM".center(7), "Core".center(6), "H264".center(6), "SDRAM".center(11)))
  print("Min Freq: | %s | %s | %s | %s |" % (MHz(ARM_MIN,4,7), MHz(CORE_MIN,3,6), MHz(0,3,6),        MHz(SDRAM_MAX,3,11)))
  print("Max Freq: | %s | %s | %s | %s |" % (MHz(ARM_MAX,4,7), MHz(CORE_MAX,3,6), MHz(H264_MAX,3,6), MHz(SDRAM_MAX,3,11)))

  if vCore and (len(vCore) - vCore.find(".")) < 5:
    vCore = "%s00V" % vCore[:-1]

  v1 = "%d, %s" % (ARM_VOLT, vCore)
  v2 = "%d, %s" % (SDRAM_VOLT, vRAM)
  v1 = "+%s" % v1 if ARM_VOLT > 0 else v1
  v2 = "+%s" % v2 if SDRAM_VOLT > 0 else v2
  print("Voltages: | %s | %s |" % (v1.center(25), v2.center(11)))

  # Chop "Other" properties up into multiple lines of limited length strings
  line = ""
  lines = []
  for item in OTHER_VARS:
    if (len(line) + len(item)) <= 80:
      line = item if line == "" else "%s, %s" % (line, item)
    else:
      lines.append(line)
      line = ""
  if line: lines.append(line)
  c=0
  for l in lines:
    c += 1
    if c == 1:
      print("   Other: %s" % l)
    else:
      print("          %s" % l)

  print("Firmware: %s" % FIRMWARE)
  print("  Codecs: %s" % " ".join(CODECS))
  printn("  Booted: %s" % BOOTED)

def ShowHelp():
  print("Usage: %s [c|m] [d#] [H#] [i <iface>] [k] [L|N|M] [o[-+]col,...] [y|Y] [x|X|r|R] [p|P] [T] [t] [g|G] [f|F] [D][A] [s|S] [q|Q] [V|U|W|C] [Z] [h]" % os.path.basename(__file__))
  print()
  print("c        Colourise output (white: minimal load or usage, then ascending through green, amber and red).")
  print("m        Monochrome output (no colourise)")
  print("d #      Specify interval (in seconds) between each iteration - default is 2")
  print("H #      Header every n iterations (0 = no header, default is 30)")
  print("J #      Exit after n iterations (0 = no auto exit (default))")
  print("i iface  Monitor network interface other than the default eth0/enx<MAC> or wlan0, eg. br1")
  print("k        Show RX/TX and Memory stats in human-friendly units (kB and MB respectively)")
  print("L        Run at lowest priority (nice +20) - default")
  print("N        Run at normal priority (nice 0)")
  print("M        Run at maximum priority (nice -20)")
  print("o cols   Comma delimited list of columns to display. Prefix column name with - to hide a column, and + to add a column. Use no prefix to replace all default columns. Column names are case-sensitive.")
  print("         eg. \"-o-RX,-TX\" to hide both RX and TX, while continuing to show all other default columns.")
  print("         eg. \"-o+V3D,+ISP,-H264\" to show V3D and ISP columns, hide H264, and continue to show all other default columns.")
  print("         eg. \"-oRX,TX\" to show only RX and TX (ignore other -col/+col definitions, and disable default columns).")
  print("         Available columns: %s" % ", ".join(DEFAULT_COLS_FILTER + EXTRA_COLS_FILTER))
  print("y/Y      Do (y)/don't (Y) show threshold event flags (U=under-voltage, F=ARM freq capped, T=currently throttled, lowercase if event has occurred in the past")
  print("r/R      Do (r)/don't (R) monitor simple CPU load and memory usage stats (not compatible with x/X)")
  print("x/X      Do (x)/don't (X) monitor detailed CPU load and memory usage stats (not compatible with r/R)")
  print("p/P      Do (p)/don't (P) monitor individual core load stats (when core count > 1)")
  print("g/G      Do (g)/don't (G) monitor additional GPU memory stats (reloc memory)")
  print("f/F      Do (f)/don't (F) monitor additional GPU memory stats (malloc memory)")
  print("s/S      Do (s)/don't (S) include any available swap memory when calculating memory statistics")
  print("q/Q      Do (q)/don't (Q) suppress configuraton information")
  print("e/E      Do (e)/don't (E) show core voltage")
  print("D        Show delta memory - negative: memory allocated, positive: memory freed")
  print("A        Show accumulated delta memory - negative: memory allocated, positive: memory freed")
  print("T        Maximum temperature is normally capped at 85C - use this option to disable temperature cap")
  print("t        Show PMIC temperature (if available, ignore if not)")
  print()
  print("V        Check version")
  print("U        Update to latest version if an update is available")
  print("W        Force update to latest version")
  print("C        Disable auto-update")
  print("          (auto-update is also disabled when running as root)")
  print()
  print("Z        Ignore any default configuration")
  print()
  print("h        Print this help")
  print()
  print("Set default properties in ~/.bcmstat.conf or ~/.config/bcmstat.conf")
  print()
  print("Note: Default behaviour is to run at lowest possible priority (L) unless N or M specified.")
  print("")
  print("Enhanced version with Raspberry Pi 5 support and improved hardware detection by pplovebobo")
  print("Chinese documentation available at: https://github.com/pplovebobo/bcmstat/blob/master/README-ZHTW.MD")

def checkVersion(show_version=False):
  global GITHUB, VERSION

  (remoteVersion, remoteHash) = get_latest_version()

  if show_version:
    printout("Current Version: v%s" % VERSION)
    printout("Latest  Version: %s" % ("v" + remoteVersion if remoteVersion else "Unknown"))
    printout("")

  if remoteVersion and remoteVersion > VERSION:
    printout("A new version of this script is available - use the \"U\" option to automatically apply update.")
    printout("")

  if show_version:
    url = GITHUB.replace("//raw.","//").replace("/master","/blob/master")
    printout("Full changelog: %s/CHANGELOG.md" % url)

def get_latest_version():
  global GITHUB
  return get_latest_version_ex("%s/%s" % (GITHUB, "VERSION"))

def get_latest_version_ex(url, headers=None, checkerror=True):
  GLOBAL_TIMEOUT = socket.getdefaulttimeout()
  ITEMS = (None, None)

  try:
    socket.setdefaulttimeout(5.0)

    if headers:
      opener = urllib2.build_opener()
      opener.addheaders = headers
      response = opener.open(url)
    else:
      response = urllib2.urlopen(url)

    if sys.version_info >= (3, 0):
      data = response.read().decode("utf-8")
    else:
      data = response.read()

    # VERSION format: "<version> <sha256>" (legacy "<version> <md5>" still accepted by length)
    items = data.replace("\n", "").split()

    if len(items) >= 2 and re.match(r"^[0-9]+(\.[0-9]+)*$", items[0]) and re.match(r"^[0-9a-fA-F]{32,128}$", items[1]):
      ITEMS = (items[0], items[1].lower())
    else:
      if checkerror: printerr("Bogus data in get_latest_version_ex(): url [%s], data [%s]" % (url, data))
  except Exception as e:
    if checkerror: printerr("Exception in get_latest_version_ex(): url [%s], text [%s]" % (url, e))

  socket.setdefaulttimeout(GLOBAL_TIMEOUT)
  return ITEMS

def _digest_matches(data, remote_hash):
  """Verify download integrity. Prefer SHA-256; accept legacy MD5 (32 hex)."""
  remote_hash = (remote_hash or "").lower()
  if len(remote_hash) == 64:
    return hashlib.sha256(data).hexdigest() == remote_hash
  if len(remote_hash) == 32:
    return hashlib.md5(data).hexdigest() == remote_hash
  return False

def downloadLatestVersion(args, autoupdate=False, forceupdate=False):
  global GITHUB, VERSION

  (remoteVersion, remoteHash) = get_latest_version()

  if autoupdate and (not remoteVersion or remoteVersion <= VERSION):
    return False

  if not remoteVersion:
    printerr("FATAL: Unable to determine version of the latest file, check internet and github.com are available.")
    return

  if not forceupdate and remoteVersion <= VERSION:
    printerr("Current version is already up to date - no update required.")
    return

  try:
    response = urllib2.urlopen("%s/%s" % (GITHUB, "bcmstat.sh"))
    data = response.read()
  except Exception as e:
    if autoupdate: return False
    printerr("Exception in downloadLatestVersion(): %s" % e)
    printerr("FATAL: Unable to download latest version, check internet and github.com are available.")
    return

  if not _digest_matches(data, remoteHash):
    if autoupdate: return False
    printerr("FATAL: Checksum of new version is incorrect, possibly corrupt download - abandoning update.")
    return

  path = os.path.realpath(__file__)
  dir = os.path.dirname(path)

  if os.path.exists("%s%s.git" % (dir, os.sep)):
    printerr("FATAL: Might be updating version in git repository... Abandoning update!")
    return

  # Refuse in-place overwrite of a non-regular or setuid/setgid file
  if os.path.exists(path):
    st_existing = os.stat(path)
    if not os.path.isfile(path):
      printerr("FATAL: Refusing to overwrite non-regular file: %s" % path)
      return
    if st_existing.st_mode & (0o4000 | 0o2000):
      printerr("FATAL: Refusing to overwrite setuid/setgid file: %s" % path)
      return

  tmp_path = "%s.%s.tmp" % (path, os.getpid())
  try:
    # Atomic replace: exclusive create beside target, then rename over it
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    with os.fdopen(fd, "wb") as tmpf:
      tmpf.write(data)
      tmpf.flush()
      os.fsync(tmpf.fileno())
    mode = 0o755
    if os.path.exists(path):
      mode = os.stat(path).st_mode & 0o777
    os.chmod(tmp_path, mode)
    os.rename(tmp_path, path)
  except Exception as e:
    try:
      if os.path.exists(tmp_path):
        os.remove(tmp_path)
    except Exception:
      pass
    if autoupdate:
      printout("NOTICE - A new version (v%s) of this script is available." % remoteVersion)
      printout("NOTICE - Use the \"U\" option to apply update.")
    else:
      printerr("FATAL: Unable to update current file, check you have write access (%s)" % e)
    return False

  printout("Successfully updated from v%s to v%s" % (VERSION, remoteVersion))
  return True

def autoUpdate(args):
  # Never auto-update when running as root — a compromised download would
  # immediately replace a privileged executable. Use explicit U/W instead.
  if hasattr(os, "geteuid") and os.geteuid() == 0:
    return
  if downloadLatestVersion(args, autoupdate=True):
    argv = list(sys.argv)
    argv.append("C")
    os.execl(sys.executable, sys.executable, *argv)

def main(args):
  global COLOUR, SUDO, LIMIT_TEMP

  # Check permissions early in the program
  check_permissions()

  HARDWARE = RPIHardware()

  INTERFACE = getDefaultInterface()

  DELAY = 2
  HDREVERY = 30
  QEVERY = 0

  COLOUR = True
  QUIET = False
  NICE_ADJUST = +20
  INCLUDE_SWAP = True
  COLUMN_FILTER = list(DEFAULT_COLS_FILTER)

  STATS_THRESHOLD = False
  STATS_THRESHOLD_CLEAR = False
  STATS_WITH_VOLTS = False
  STATS_WITH_PMIC_TEMP = False
  STATS_CPU_MEM = False
  STATS_UTILISATION = False
  SIMPLE_UTILISATION = False
  STATS_CPU_CORE= False
  STATS_GPU_R = False
  STATS_GPU_M = False

  STATS_DELTAS = False
  STATS_ACCUMULATED = False

  HUMAN_READABLE = False

  CHECK_UPDATE = True

  IGNORE_DEFAULTS = False

  # Pre-process command line args to determine if we should
  # ignored the stored defaults
  VALUE = False
  for x in " ".join(args):
    if x == " ":
      VALUE = False
      continue

    if not (VALUE or (x >= "0" and x <= "9")):
      if x == "Z":
        IGNORE_DEFAULTS = True
        break
      VALUE = x in ["i", "d", "h"]

  oargs = args

  # Read default settings from config file
  # Can be overidden by command line.
  if IGNORE_DEFAULTS == False:
    config1 = os.path.expanduser("~/.bcmstat.conf")
    config2 = os.path.expanduser("~/.config/bcmstat.conf")
    if os.path.exists(config1):
      args.insert(0, readfile(config1))
    elif os.path.exists(config2):
      args.insert(0, readfile(config2))

  # Crude attempt at argument parsing as I don't want to use argparse
  # but instead try and keep it vaguely more shell-like, ie. -xcd10
  # rather than -x -c -d 10 etc.
  argp = [("", "")]
  i = 0
  VALUE = False
  for x in " ".join(args):
    if x == " ":
      VALUE = False
      continue

    if VALUE or (x >= "0" and x <= "9"):
      t = (argp[i][0], "%s%s" % (argp[i][1], x))
      argp[i] = t
    else:
      argp.append((x,""))
      VALUE = x in ["i", "o", "d", "h"]
      i += 1

  del argp[0]

  for arg in argp:
    a1 = arg[0]
    a2 = arg[1]

    if a1 == "c":
      COLOUR = True
    elif a1 == "m":
      COLOUR = False
    elif a1 == "d":
      DELAY = int(a2)
    elif a1 == "H":
      HDREVERY = int(a2)
    elif a1 == "J":
      QEVERY = int(a2)

    elif a1 == "i":
      # IFNAMSIZ is 16 (incl. NUL); only allow safe interface name characters
      if not a2 or not re.match(r"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,14}$", a2):
        printerr("Invalid network interface name: [%s]" % a2)
        sys.exit(2)
      INTERFACE = a2

    elif a1 == "o":
      newCols = []
      invalidCols = []
      ALL_COLS = DEFAULT_COLS_FILTER + EXTRA_COLS_FILTER
      for column in a2.split(","):
        if column:
          if column.startswith("-"):
            colname = column[1:]
            if colname in COLUMN_FILTER:
              COLUMN_FILTER.remove(colname)
          elif column.startswith("+"):
            colname = column[1:]
            if colname not in COLUMN_FILTER:
              COLUMN_FILTER.append(colname)
          else:
            colname = column
            newCols.append(column)

          if colname and colname not in ALL_COLS:
            invalidCols.append(colname)

      if invalidCols:
        print("Unknown column(s) specified: %s" % ", ".join(sorted(set(invalidCols))))
        sys.exit(2)

      if newCols:
        COLUMN_FILTER = newCols

    elif a1 == "L":
      NICE_ADJUST = +20
    elif a1 == "N":
      NICE_ADJUST = 0
    elif a1 == "M":
      NICE_ADJUST = -20

    elif a1 == "e":
      STATS_WITH_VOLTS = True
    elif a1 == "E":
      STATS_WITH_VOLTS = False

    elif a1 == "g":
      STATS_GPU_R = True
    elif a1 == "G":
      STATS_GPU_R = False

    elif a1 == "f":
      STATS_GPU_M = True
    elif a1 == "F":
      STATS_GPU_M = False

    elif a1 == "y":
      STATS_THRESHOLD = True
    elif a1 == "Y":
      STATS_THRESHOLD = False

    elif a1 == "r":
      STATS_CPU_MEM = True
      SIMPLE_UTILISATION = True
      STATS_UTILISATION = False
    elif a1 == "R":
      STATS_CPU_MEM = False
      SIMPLE_UTILISATION = False

    elif a1 == "x":
      STATS_CPU_MEM = True
      SIMPLE_UTILISATION = False
      STATS_UTILISATION = True
    elif a1 == "X":
      STATS_CPU_MEM = False
      STATS_UTILISATION = False

    elif a1 == "p":
      STATS_CPU_CORE = True
    elif a1 == "P":
      STATS_CPU_CORE = False

    elif a1 == "T":
      LIMIT_TEMP = False

    elif a1 == "t":
      STATS_WITH_PMIC_TEMP = True

    elif a1 == "D":
      STATS_DELTAS = True

    elif a1 == "A":
      STATS_ACCUMULATED = True

    elif a1 == "k":
      HUMAN_READABLE = True

    elif a1 == "s":
      INCLUDE_SWAP = True
    elif a1 == "S":
      INCLUDE_SWAP = False

    elif a1 == "q":
      QUIET = True
    elif a1 == "Q":
      QUIET = False

    elif a1 == "V":
      checkVersion(True)
      return
    elif a1 == "U":
      downloadLatestVersion(oargs, forceupdate=False)
      return
    elif a1 == "W":
      downloadLatestVersion(oargs, forceupdate=True)
      return
    elif a1 == "C":
      CHECK_UPDATE = False

    elif a1 == "h":
      ShowHelp()
      return

    elif a1 in ["-", "Z"]:
      pass

    else:
      printn("Sorry, don't understand option [%s] - exiting" % a1)
      sys.exit(2)

  # D/A leak tracking needs RAM and GPU reloc samples. Enable collectors
  # even when a custom -o list omits their display columns.
  if STATS_DELTAS or STATS_ACCUMULATED:
    STATS_GPU_R = True
    required_cols = ["MEMfree", "GPUfree"]
    if STATS_DELTAS:
      required_cols.append("MEMdelta")
    if STATS_ACCUMULATED:
      required_cols.append("MEMaccum")
    for required_col in required_cols:
      if required_col not in COLUMN_FILTER:
        COLUMN_FILTER.append(required_col)

  if CHECK_UPDATE:
    path = os.path.realpath(__file__)
    dir = os.path.dirname(path)
    if os.access(dir, os.W_OK):
      autoUpdate(oargs)

  # Do we need sudo to raise process priority or run vcdbg?
  if getpass.getuser() != "root": SUDO = "sudo "

  # Find out where vcgencmd/vcdbg binaries are...
  find_vcgencmd_vcdbg()

  # Collect basic system configuration
  sysinfo = getsysinfo(HARDWARE)

  if not QUIET:
    ShowConfig(NICE_ADJUST, {-20: "maximum", 0: "normal", 20: "lowest"}.get(NICE_ADJUST, "custom"), sysinfo, oargs)
    print("")

  # Exit if only showing config
  if not any(arg[0] for arg in argp if arg[0] not in ['-', 'Z', 'h', 'V', 'U', 'W', 'C']):
    return

  # Set process priority
  try:
    current_priority = os.getpriority(os.PRIO_PROCESS, 0)
    if NICE_ADJUST != current_priority:
      os.setpriority(os.PRIO_PROCESS, 0, NICE_ADJUST)
  except:
    pass

  # Setup storage for historical data
  IRQ        = [(0, 0), (0, 0), (0, 0)]
  NET        = [(0, 0), (0, 0), (0, 0)]
  BCM2835    = [(0, 0), (0, 0), (0, 0)]
  PROC       = [(0, 0), (0, 0), (0, 0)]
  CPU        = [(0, 0), (0, 0), (0, 0)]
  CPUSIMPLE  = [(0, 0), (0, 0), (0, 0)]
  CORES      = [(0, 0), (0, 0), (0, 0)]
  MEM        = [(0, 0), (0, 0), (0, 0)]
  GPU        = [(0, 0), (0, 0), (0, 0)]
  MEMDELTAS  = [(0, 0), (0, 0), (0, 0)]
  THRESHOLD  = [(0, 0), (0, 0), (0, 0)]

  # Initial header
  header_count = HDREVERY

  # Main monitoring loop
  iteration = 0
  try:
    while True:
      iteration += 1

      # Print header every HDREVERY iterations
      if header_count >= HDREVERY and HDREVERY > 0:
        print_header(COLUMN_FILTER, sysinfo)
        header_count = 0
      header_count += 1

      # Collect all data
      if "IRQ" in COLUMN_FILTER:
        getIRQ(IRQ, COLUMN_FILTER, sysinfo)

      if any(col in COLUMN_FILTER for col in ["RX", "TX"]):
        getNetwork(NET, COLUMN_FILTER, INTERFACE)

      if any(col in COLUMN_FILTER for col in ["UFT", "ARM", "Core", "H264", "V3D", "ISP", "TempCore", "TempPMIC", "Vcore"]):
        getBCM283X(BCM2835, COLUMN_FILTER, STATS_WITH_VOLTS, STATS_WITH_PMIC_TEMP)

      if STATS_CPU_MEM or STATS_CPU_CORE:
        getProcStats(PROC, COLUMN_FILTER)

      if STATS_CPU_MEM and SIMPLE_UTILISATION:
        getSimpleCPULoad(CPUSIMPLE, COLUMN_FILTER, PROC, sysinfo)

      if STATS_CPU_MEM and STATS_UTILISATION:
        getCPULoad(CPU, COLUMN_FILTER, PROC, sysinfo)

      if STATS_CPU_CORE:
        getCoreStats(CORES, COLUMN_FILTER, PROC)

      if any(col in COLUMN_FILTER for col in ["MEMfree", "MEMused"]):
        getMemory(MEM, COLUMN_FILTER, INCLUDE_SWAP)

      if (STATS_GPU_R or STATS_GPU_M) and VCGENCMD and (VCGENCMD_GET_MEM or VCDBGCMD):
        getGPUMem(GPU, COLUMN_FILTER, STATS_GPU_R, STATS_GPU_M)

      if STATS_DELTAS or STATS_ACCUMULATED:
        getMemDeltas(MEMDELTAS, COLUMN_FILTER, MEM, GPU)

      if STATS_THRESHOLD:
        sysinfo["hardware"].GetThresholdValues(THRESHOLD, COLUMN_FILTER, STATS_THRESHOLD_CLEAR)

      # Print data line
      print_data_line(COLUMN_FILTER, sysinfo, BCM2835, IRQ, NET, CPU, CPUSIMPLE, CORES, MEM, GPU, MEMDELTAS, THRESHOLD, HUMAN_READABLE)

      # Exit after specified iterations
      if QEVERY > 0 and iteration >= QEVERY:
        break

      # Sleep until next iteration
      time.sleep(DELAY)

  except KeyboardInterrupt:
    print("\nMonitoring stopped by user")

def print_header(columns, sysinfo):
  """Print the header row for monitoring data"""
  header_parts = []
  
  for col in columns:
    if col == "UFT":
      header_parts.append("UFT")
    elif col == "Vcore":
      header_parts.append("Vcore")
    elif col == "ARM":
      header_parts.append("ARM")
    elif col == "Core":
      header_parts.append("Core")
    elif col == "H264":
      header_parts.append("H264")
    elif col == "V3D":
      header_parts.append("V3D")
    elif col == "ISP":
      header_parts.append("ISP")
    elif col == "TempCore":
      header_parts.append("Temp")
    elif col == "TempPMIC":
      header_parts.append("PMIC")
    elif col == "IRQ":
      header_parts.append("IRQ/s")
    elif col == "RX":
      header_parts.append("RX B/s")
    elif col == "TX":
      header_parts.append("TX B/s")
    elif col == "CPU":
      header_parts.append("CPU%")
    elif col == "CPUuser":
      header_parts.append("user%")
    elif col == "CPUnice":
      header_parts.append("nice%")
    elif col == "CPUsys":
      header_parts.append("sys%")
    elif col == "CPUidle":
      header_parts.append("idle%")
    elif col == "CPUiowt":
      header_parts.append("iowt%")
    elif col == "CPUirq":
      header_parts.append("irq%")
    elif col == "CPUs/irq":
      header_parts.append("sirq%")
    elif col == "CPUtotal":
      header_parts.append("total%")
    elif col == "GPUfree":
      header_parts.append("GPU MB")
    elif col == "MEMfree":
      header_parts.append("MEMfree")
    elif col == "MEMused":
      header_parts.append("MEMused")
    elif col == "MEMdelta":
      header_parts.append("ΔMem")
    elif col == "MEMaccum":
      header_parts.append("∑Mem")
  
  print(" | ".join(f"{part:>8}" for part in header_parts))
  print("-" * (len(header_parts) * 11 - 3))

def print_data_line(columns, sysinfo, bcm, irq, net, cpu, cpusimple, cores, mem, gpu, memdeltas, threshold, human_readable):
  """Print a single line of monitoring data"""
  data_parts = []
  
  for col in columns:
    if col == "UFT":
      if threshold[0][0] != 0:
        flags = ""
        th = threshold[0][1]
        flags += "U" if th["under-voltage"][0] else ("u" if th["under-voltage"][1] else " ")
        flags += "F" if th["arm-capped"][0] else ("f" if th["arm-capped"][1] else " ")
        flags += "T" if th["throttled"][0] else ("t" if th["throttled"][1] else " ")
        data_parts.append(f"{flags:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "Vcore":
      if bcm[0][0] != 0 and bcm[0][1][9]:
        data_parts.append(f"{bcm[0][1][9]:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "ARM":
      if bcm[0][0] != 0 and bcm[0][1][0] > 0:
        freq = int(bcm[0][1][0] / 1e6)
        limits = sysinfo["limits"]["arm"]
        formatted = colourise(freq, "%d", limits[0], None, limits[1], False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "Core":
      if bcm[0][0] != 0 and bcm[0][1][1] > 0:
        freq = int(bcm[0][1][1] / 1e6)
        limits = sysinfo["limits"]["core"]
        formatted = colourise(freq, "%d", limits[0], None, limits[1], False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "H264":
      if bcm[0][0] != 0 and bcm[0][1][2] > 0:
        freq = int(bcm[0][1][2] / 1e6)
        limits = sysinfo["limits"]["h264"]
        formatted = colourise(freq, "%d", limits[0], None, limits[1], False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "V3D":
      if bcm[0][0] != 0 and bcm[0][1][3] > 0:
        freq = int(bcm[0][1][3] / 1e6)
        limits = sysinfo["limits"]["v3d"]
        formatted = colourise(freq, "%d", limits[0], None, limits[1], False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "ISP":
      if bcm[0][0] != 0 and bcm[0][1][4] > 0:
        freq = int(bcm[0][1][4] / 1e6)
        limits = sysinfo["limits"]["isp"]
        formatted = colourise(freq, "%d", limits[0], None, limits[1], False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "TempCore":
      if bcm[0][0] != 0 and bcm[0][1][5] is not None and bcm[0][1][5] > 0:
        temp = bcm[0][1][5] / 1000
        formatted = colourise(temp, "%.1f", 50, 70, 80, False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "TempPMIC":
      if bcm[0][0] != 0 and bcm[0][1][7] is not None and bcm[0][1][7] > 0:
        temp = bcm[0][1][7]
        formatted = colourise(temp, "%.1f", 50, 70, 80, False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "IRQ":
      if irq[0][0] != 0:
        data_parts.append(f"{irq[0][1][0]:>8d}")
      else:
        data_parts.append(" " * 8)
    elif col == "RX":
      if net[0][0] != 0:
        if human_readable:
          data_parts.append(f"{format_bytes(net[0][1][0]):>8}")
        else:
          data_parts.append(f"{net[0][1][0]:>8d}")
      else:
        data_parts.append(" " * 8)
    elif col == "TX":
      if net[0][0] != 0:
        if human_readable:
          data_parts.append(f"{format_bytes(net[0][1][1]):>8}")
        else:
          data_parts.append(f"{net[0][1][1]:>8d}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPU":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][0]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUuser":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][0]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUnice":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][1]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUsys":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][2]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUidle":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][3]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUiowt":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][4]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUirq":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][5]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUs/irq":
      if cpu[0][0] != 0:
        data_parts.append(f"{cpu[0][1][6]:>8.2f}")
      else:
        data_parts.append(" " * 8)
    elif col == "CPUtotal":
      if cpu[0][0] != 0 or cpusimple[0][0] != 0:
        if cpusimple[0][0] != 0:
          total = cpusimple[0][1][3]
        else:
          total = cpu[0][1][7]
        formatted = colourise(total, "%.2f", 25, 50, 75, False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "MEMfree":
      if mem[0][0] != 0:
        if human_readable:
          data_parts.append(f"{format_bytes(mem[0][1][1] * 1024):>8}")
        else:
          data_parts.append(f"{mem[0][1][1]:>8d}")
      else:
        data_parts.append(" " * 8)
    elif col == "MEMused":
      if mem[0][0] != 0:
        formatted = colourise(mem[0][1][2], "%.2f", 25, 50, 75, False)
        data_parts.append(f"{formatted:>8}")
      else:
        data_parts.append(" " * 8)
    elif col == "GPUfree":
      if gpu[0][0] != 0 and "reloc" in gpu[0][1]:
        free_mb = gpu[0][1]["reloc"][1] / (1024 * 1024)
        data_parts.append(f"{free_mb:>8.1f}")
      else:
        data_parts.append(" " * 8)
    elif col == "MEMdelta":
      if memdeltas[0][0] != 0:
        delta = memdeltas[0][1][0]
        data_parts.append(f"{delta:>8d}")
      else:
        data_parts.append(" " * 8)
    elif col == "MEMaccum":
      if memdeltas[0][0] != 0:
        accum = memdeltas[0][1][2]
        data_parts.append(f"{accum:>8d}")
      else:
        data_parts.append(" " * 8)
    else:
      data_parts.append(" " * 8)
  
  print(" | ".join(data_parts))

def format_bytes(bytes_val):
  """Format bytes in human readable format"""
  if bytes_val >= 1024 * 1024:
    return f"{bytes_val / (1024 * 1024):>6.1f}M"
  elif bytes_val >= 1024:
    return f"{bytes_val / 1024:>6.1f}K"
  else:
    return f"{bytes_val:>8d}"

if __name__ == "__main__":
  try:
    main(sys.argv[1:])
  except (KeyboardInterrupt, SystemExit) as e:
    print()
    if type(e) == SystemExit: sys.exit(int(str(e)))
