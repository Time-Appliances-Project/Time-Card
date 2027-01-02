// Windows USB host-stack time synchronization. The tracking handle belongs
// to the controller upstream of the selected physical MIDI device.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>
#include <setupapi.h>
#include <cfgmgr32.h>
#include <wchar.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

static const GUID controller_class = {0x3abf6f2d,0x71c4,0x462a,{0x8a,0x92,0x1e,0x68,0x61,0xe6,0xaf,0x27}};
static const DEVPROPKEY container_key = {{0x8c7ed206,0x3f8a,0x4827,{0xb3,0xab,0xae,0x9e,0x1f,0xae,0xfc,0x6c}},2};
// Public usbioctl.h ABI, including one-byte packing, for older SDK headers.
#pragma pack(push,1)
typedef struct {HANDLE token; BOOLEAN startup_delay;} Start;
typedef struct {HANDLE token; ULONG input_frame,input_micro; LARGE_INTEGER input_qpc,frequency; ULONG accuracy,generation;
                LARGE_INTEGER qpc; ULONG frame,micro,usb_frame;} Frame;
#pragma pack(pop)
#define USB_TIME(n) CTL_CODE(FILE_DEVICE_UNKNOWN,n,METHOD_BUFFERED,FILE_ANY_ACCESS)
typedef struct {HANDLE controller,token; DEVINST device;} Tracker;
void ispcs_ptm_close(Tracker *t) {
    if (!t) return;
    DWORD used;
    if (t->token) DeviceIoControl(t->controller,USB_TIME(287),&t->token,sizeof(HANDLE),&t->token,sizeof(HANDLE),&used,NULL);
    CloseHandle(t->controller); free(t);
}
DWORD ispcs_ptm_open(const GUID *container, Tracker **out) {
    *out=NULL;
    HDEVINFO devices=SetupDiGetClassDevsW(NULL,L"USB",NULL,DIGCF_ALLCLASSES|DIGCF_PRESENT);
    if(devices==INVALID_HANDLE_VALUE) return GetLastError();
    DEVINST device=0; unsigned matches=0;
    for(DWORD i=0;;i++) {
        SP_DEVINFO_DATA entry={0}; entry.cbSize=sizeof(entry); GUID found; DEVPROPTYPE type; DWORD size; WCHAR id[MAX_DEVICE_ID_LEN];
        if(!SetupDiEnumDeviceInfo(devices,i,&entry)) break;
        if(!SetupDiGetDeviceInstanceIdW(devices,&entry,id,MAX_DEVICE_ID_LEN,NULL) ||
           _wcsnicmp(id,L"USB\\VID_0B95&PID_1790\\",wcslen(L"USB\\VID_0B95&PID_1790\\"))) continue;
        if(SetupDiGetDevicePropertyW(devices,&entry,&container_key,&type,(BYTE*)&found,sizeof(found),&size,0) &&
           type==DEVPROP_TYPE_GUID && size==sizeof(found) && !memcmp(container,&found,sizeof(found))) {matches++;device=entry.DevInst;}
    }
    SetupDiDestroyDeviceInfoList(devices);
    if(matches!=1) return ERROR_DEVICE_NOT_CONNECTED;
    DEVINST ancestor=device,parent;
    while(CM_Get_Parent(&parent,ancestor,0)==CR_SUCCESS) {
        ancestor=parent;
        WCHAR id[MAX_DEVICE_ID_LEN]; ULONG count=0;
        if(CM_Get_Device_IDW(ancestor,id,MAX_DEVICE_ID_LEN,0)!=CR_SUCCESS ||
           CM_Get_Device_Interface_List_SizeW(&count,(GUID*)&controller_class,id,0)!=CR_SUCCESS || count<2) continue;
        WCHAR *path=calloc(count,sizeof(WCHAR)); if(!path) return ERROR_OUTOFMEMORY;
        if(CM_Get_Device_Interface_ListW((GUID*)&controller_class,id,path,count,0)!=CR_SUCCESS || !path[0] || path[wcslen(path)+1]) {free(path);return ERROR_NOT_FOUND;}
        HANDLE controller=CreateFileW(path,0,FILE_SHARE_READ|FILE_SHARE_WRITE,NULL,OPEN_EXISTING,0,NULL); free(path);
        if(controller==INVALID_HANDLE_VALUE) return GetLastError();
        Tracker *t=calloc(1,sizeof(*t)); if(!t){CloseHandle(controller);return ERROR_OUTOFMEMORY;}
        t->controller=controller;t->device=device;
        Start s={0};DWORD used;
        if(!DeviceIoControl(controller,USB_TIME(285),&s,sizeof(s),&s,sizeof(s),&used,NULL)){DWORD e=GetLastError();ispcs_ptm_close(t);return e;}
        t->token=s.token;
        if(used!=sizeof(s)||!s.token){ispcs_ptm_close(t);return ERROR_INVALID_DATA;}
        *out=t;return 0;
    }
    return ERROR_NOT_FOUND;
}
typedef struct {int64_t qpc,frequency; uint32_t microframe,accuracy,generation;} Observation;
int64_t ispcs_ptm_counter(void) {
    LARGE_INTEGER ticks;
    return QueryPerformanceCounter(&ticks) ? ticks.QuadPart : 0;
}
DWORD ispcs_ptm_observe(Tracker *t, Observation *out) {
    ULONG status,problem;
    if(CM_Get_DevNode_Status(&status,&problem,t->device,0)!=CR_SUCCESS || !(status & DN_STARTED) || problem) return ERROR_DEVICE_NOT_CONNECTED;
    Frame f={0}; DWORD used; LARGE_INTEGER frequency;
    f.token=t->token;
    if(!DeviceIoControl(t->controller,USB_TIME(286),&f,sizeof(f),&f,sizeof(f),&used,NULL)) return GetLastError();
    if(!QueryPerformanceFrequency(&frequency)) return ERROR_INVALID_DATA;
    if(used!=sizeof(f)||frequency.QuadPart<=0||frequency.QuadPart!=f.frequency.QuadPart||f.qpc.QuadPart<=0||
       f.frame>2047||f.micro>7||f.accuracy>32) return ERROR_INVALID_DATA;
    out->qpc=f.qpc.QuadPart;out->frequency=frequency.QuadPart;
    out->microframe=f.frame*8+f.micro;out->accuracy=f.accuracy;out->generation=f.generation;return 0;
}
