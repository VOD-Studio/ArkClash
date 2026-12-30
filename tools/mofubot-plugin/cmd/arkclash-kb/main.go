package main

import (
	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/app"
	"github.com/VOD-Studio/arkclash-mofubot-plugin/kbdata"
)

func main() {
	app.New(kbdata.Files).Serve()
}
