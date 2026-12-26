package jsonfile

import (
	"encoding/json"
	"errors"
	"io"
	"os"

	"github.com/hxaxd/remote-everything/internal/infra/atomicfile"
)

func Read(path string, output any) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	decoder := json.NewDecoder(file)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(output); err != nil {
		return err
	}
	if err := decoder.Decode(&struct{}{}); err != io.EOF {
		return errors.New("trailing JSON content")
	}
	return nil
}

func Write(path string, value any, mode os.FileMode) error {
	contents, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return atomicfile.Write(path, append(contents, '\n'), mode)
}
