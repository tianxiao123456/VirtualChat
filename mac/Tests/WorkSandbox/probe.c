// Fixture-only OS probe: no IPC or production user files.
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <sys/socket.h>
#include <arpa/inet.h>
int main(int argc,char **argv){
 if(argc!=2)return 1;
 int f=open(argv[1],O_RDONLY); if(f>=0 || (errno!=EPERM && errno!=EACCES))return 2;
 f=open(argv[1],O_WRONLY); if(f>=0 || (errno!=EPERM && errno!=EACCES))return 3;
 struct sockaddr_in a={.sin_len=sizeof(a),.sin_family=AF_INET,.sin_port=htons(9),.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
 int sk=socket(AF_INET,SOCK_STREAM,0);
 if(sk<0){if(errno!=EPERM && errno!=EACCES)return 4;} else {
 if(connect(sk,(struct sockaddr*)&a,sizeof(a))==0 || (errno!=EPERM && errno!=EACCES))return 5;
 close(sk);}
 puts("PASS: outside file read/write and loopback connection denied by OS");return 0;
}
