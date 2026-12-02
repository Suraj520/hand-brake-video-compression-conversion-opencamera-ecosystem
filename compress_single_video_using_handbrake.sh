'''
sudo apt-get install handbrake-cli
sudo apt-get install handbrake
'''

HandBrakeCLI \
  -i "/home/hoster/Rocket Science/Rocket science/Rocket propulsion elements/videoplayback (3).mp4" \
  -o "/home/hoster/Rocket Science/test_240p.mp4" \
  -e x264 \
  -q 25 \
  --encoder-preset veryfast \
  -w 426 \
  -l 240 \
  -E av_aac \
  -B 96 \
  -O
