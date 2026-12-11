#include <unistd.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#define AUX "/usr/lib/qvd/bin/qvd-client-slaveclient-usbip-aux"

int main( int argc, char ** argv, char ** envp )
{
              if( argc < 2 ) { fprintf( stderr, "Usage: %s action [args]\n", AUX ); return(1); }

              /* Remote (TCP) actions only relay bytes: run them as the calling user */
              if( !strcmp( argv[1], "connect_remote" ) || !strcmp( argv[1], "disconnect_remote" ) ) {
                  if( setgid(getgid()) < 0 ) { perror( "setgid" ); exit(1); }
                  if( setuid(getuid()) < 0 ) { perror( "setuid" ); exit(1); }
                  execve( AUX, argv, envp );
              } else {
                  /* Local export needs root: never pass the caller's environment or cwd */
                  char env_path[] = "PATH=/usr/sbin:/usr/bin:/sbin:/bin";
                  char env_home[] = "HOME=/root";
                  char * clean_envp[] = { env_path, env_home, NULL };
                  if( setgid(getegid()) < 0 ) { perror( "setgid" ); exit(1); }
                  if( setuid(geteuid()) < 0 ) { perror( "setuid" ); exit(1); }
                  umask(022);
                  if( chdir("/") < 0 ) { perror( "chdir" ); exit(1); }
                  execve( AUX, argv, clean_envp );
              }
              perror("Failed to execute " AUX);
              return(1);
}
