//go:build windows

package metrics

import (
	"runtime"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	kernel32                 = windows.NewLazySystemDLL("kernel32.dll")
	procGetSystemTimes       = kernel32.NewProc("GetSystemTimes")
	procGlobalMemoryStatusEx = kernel32.NewProc("GlobalMemoryStatusEx")

	psapi                    = windows.NewLazySystemDLL("psapi.dll")
	procGetProcessMemoryInfo = psapi.NewProc("GetProcessMemoryInfo")

	pdh                              = windows.NewLazySystemDLL("pdh.dll")
	procPdhOpenQueryW                = pdh.NewProc("PdhOpenQueryW")
	procPdhAddEnglishCounterW        = pdh.NewProc("PdhAddEnglishCounterW")
	procPdhCollectQueryData          = pdh.NewProc("PdhCollectQueryData")
	procPdhGetFormattedCounterArrayW = pdh.NewProc("PdhGetFormattedCounterArrayW")
	procPdhCloseQuery                = pdh.NewProc("PdhCloseQuery")
)

const (
	pdhFmtDouble = 0x00000200
	pdhMoreData  = 0x800007D2
)

type memoryStatusEx struct {
	Length               uint32
	MemoryLoad           uint32
	TotalPhys            uint64
	AvailPhys            uint64
	TotalPageFile        uint64
	AvailPageFile        uint64
	TotalVirtual         uint64
	AvailVirtual         uint64
	AvailExtendedVirtual uint64
}

type processMemoryCounters struct {
	CB                         uint32
	PageFaultCount             uint32
	PeakWorkingSetSize         uintptr
	WorkingSetSize             uintptr
	QuotaPeakPagedPoolUsage    uintptr
	QuotaPagedPoolUsage        uintptr
	QuotaPeakNonPagedPoolUsage uintptr
	QuotaNonPagedPoolUsage     uintptr
	PagefileUsage              uintptr
	PeakPagefileUsage          uintptr
}

type pdhFmtCounterValueDouble struct {
	CStatus     uint32
	_           uint32
	DoubleValue float64
}

type pdhFmtCounterValueItemW struct {
	SzName   *uint16
	FmtValue pdhFmtCounterValueDouble
}

type platformState struct {
	hasSysCPU  bool
	prevIdle   uint64
	prevKernel uint64
	prevUser   uint64

	prevProcPID  int
	prevProcTick uint64
	prevProcTime time.Time

	gpuInit    bool
	gpuQuery   uintptr
	gpuCounter uintptr
	gpuPrimed  bool
}

func filetimeToUint64(ft windows.Filetime) uint64 {
	return uint64(ft.HighDateTime)<<32 | uint64(ft.LowDateTime)
}

func (s *Sampler) samplePlatform(pid int) Sample {
	var out Sample

	// 1. System CPU % via GetSystemTimes delta.
	var idleFT, kernelFT, userFT windows.Filetime
	if r, _, _ := procGetSystemTimes.Call(
		uintptr(unsafe.Pointer(&idleFT)),
		uintptr(unsafe.Pointer(&kernelFT)),
		uintptr(unsafe.Pointer(&userFT)),
	); r != 0 {
		idle := filetimeToUint64(idleFT)
		kernel := filetimeToUint64(kernelFT)
		user := filetimeToUint64(userFT)
		if s.osState.hasSysCPU {
			dIdle := idle - s.osState.prevIdle
			dTotal := (kernel - s.osState.prevKernel) + (user - s.osState.prevUser)
			if dTotal > 0 && dTotal >= dIdle {
				out.CPUPercent = ptrFloat(float64(dTotal-dIdle) * 100 / float64(dTotal))
			}
		}
		s.osState.hasSysCPU = true
		s.osState.prevIdle = idle
		s.osState.prevKernel = kernel
		s.osState.prevUser = user
	}

	// 2. System RAM via GlobalMemoryStatusEx.
	var mem memoryStatusEx
	mem.Length = uint32(unsafe.Sizeof(mem))
	if r, _, _ := procGlobalMemoryStatusEx.Call(uintptr(unsafe.Pointer(&mem))); r != 0 && mem.TotalPhys > 0 {
		const mb = 1024 * 1024
		out.RAMTotalMB = mem.TotalPhys / mb
		if mem.TotalPhys >= mem.AvailPhys {
			out.RAMUsedMB = (mem.TotalPhys - mem.AvailPhys) / mb
		}
	}

	// 3. Active game process CPU % and Working Set RAM.
	if pid > 0 {
		if h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, uint32(pid)); err == nil {
			var cTime, eTime, kTime, uTime windows.Filetime
			if windows.GetProcessTimes(h, &cTime, &eTime, &kTime, &uTime) == nil {
				now := time.Now()
				ticks := filetimeToUint64(kTime) + filetimeToUint64(uTime)
				if s.osState.prevProcPID == pid && !s.osState.prevProcTime.IsZero() {
					wall100ns := float64(now.Sub(s.osState.prevProcTime).Nanoseconds()) / 100.0
					if wall100ns > 0 && ticks >= s.osState.prevProcTick {
						cpus := float64(max(runtime.NumCPU(), 1))
						pct := float64(ticks-s.osState.prevProcTick) * 100.0 / (wall100ns * cpus)
						out.ProcCPUPercent = ptrFloat(pct)
					}
				}
				s.osState.prevProcPID = pid
				s.osState.prevProcTick = ticks
				s.osState.prevProcTime = now
			}
			var pmc processMemoryCounters
			pmc.CB = uint32(unsafe.Sizeof(pmc))
			if r, _, _ := procGetProcessMemoryInfo.Call(uintptr(h), uintptr(unsafe.Pointer(&pmc)), uintptr(pmc.CB)); r != 0 {
				out.ProcRAMMB = uint64(pmc.WorkingSetSize) / (1024 * 1024)
			}
			windows.CloseHandle(h)
		}
	} else {
		s.osState.prevProcPID = 0
		s.osState.prevProcTime = time.Time{}
	}

	// 4. GPU 3D engine utilization via PDH (same counter Task Manager uses).
	if pct, ok := s.sampleGPU(); ok {
		out.GPUPercent = ptrFloat(pct)
	}

	return out
}

func (s *Sampler) sampleGPU() (float64, bool) {
	if !s.osState.gpuInit {
		s.osState.gpuInit = true
		if procPdhOpenQueryW.Find() != nil || procPdhAddEnglishCounterW.Find() != nil ||
			procPdhCollectQueryData.Find() != nil || procPdhGetFormattedCounterArrayW.Find() != nil {
			return 0, false
		}
		var q uintptr
		if r, _, _ := procPdhOpenQueryW.Call(0, 0, uintptr(unsafe.Pointer(&q))); r != 0 || q == 0 {
			return 0, false
		}
		path, err := windows.UTF16PtrFromString(`\GPU Engine(*engtype_3D)\Utilization Percentage`)
		if err != nil {
			procPdhCloseQuery.Call(q)
			return 0, false
		}
		var c uintptr
		if r, _, _ := procPdhAddEnglishCounterW.Call(q, uintptr(unsafe.Pointer(path)), 0, uintptr(unsafe.Pointer(&c))); r != 0 || c == 0 {
			procPdhCloseQuery.Call(q)
			return 0, false
		}
		s.osState.gpuQuery = q
		s.osState.gpuCounter = c
		// First collect primes the rate counter.
		if r, _, _ := procPdhCollectQueryData.Call(q); r == 0 {
			s.osState.gpuPrimed = true
		}
		return 0, false
	}
	if s.osState.gpuQuery == 0 || s.osState.gpuCounter == 0 {
		return 0, false
	}
	if r, _, _ := procPdhCollectQueryData.Call(s.osState.gpuQuery); r != 0 {
		return 0, false
	}
	if !s.osState.gpuPrimed {
		s.osState.gpuPrimed = true
		return 0, false
	}
	var bufSize, itemCount uint32
	r, _, _ := procPdhGetFormattedCounterArrayW.Call(
		s.osState.gpuCounter,
		pdhFmtDouble,
		uintptr(unsafe.Pointer(&bufSize)),
		uintptr(unsafe.Pointer(&itemCount)),
		0,
	)
	if r != pdhMoreData || bufSize == 0 || itemCount == 0 {
		return 0, false
	}
	buf := make([]byte, bufSize)
	r, _, _ = procPdhGetFormattedCounterArrayW.Call(
		s.osState.gpuCounter,
		pdhFmtDouble,
		uintptr(unsafe.Pointer(&bufSize)),
		uintptr(unsafe.Pointer(&itemCount)),
		uintptr(unsafe.Pointer(&buf[0])),
	)
	if r != 0 || itemCount == 0 {
		return 0, false
	}
	items := unsafe.Slice((*pdhFmtCounterValueItemW)(unsafe.Pointer(&buf[0])), itemCount)
	var sum float64
	for _, item := range items {
		if item.FmtValue.CStatus == 0 && item.FmtValue.DoubleValue > 0 {
			sum += item.FmtValue.DoubleValue
		}
	}
	if sum > 100 {
		sum = 100
	}
	return sum, true
}

func (s *Sampler) closePlatform() {
	if s.osState.gpuQuery != 0 {
		procPdhCloseQuery.Call(s.osState.gpuQuery)
		s.osState.gpuQuery = 0
		s.osState.gpuCounter = 0
	}
}
