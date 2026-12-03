//go:build !windows

package native

func (SystemBorderHost) Start(int) BorderSession {
	return noBorderSession{}
}
