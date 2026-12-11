DIST=dist/
LIB=lib/
SRC=$(LIB)src/
CLI=$(SRC)cli/
BIN=~/bin/
CSV=$(SRC)support/csv/

STANDARD=pubspec.yaml $(CLI)processor.dart $(CLI)mapper.dart $(CLI)util.dart $(DIST)


.PHONY: all tests ggrep gitcheck check_imports mkd mkenv ee gitty backup-logs win-list

all: tests build

$(DIST):
	@mkdir -p $(DIST)

tests:
	@dart test test

ggrep: $(BIN)ggrep

gitcheck: $(BIN)gitcheck

mkd: $(BIN)mkd

mkenv: $(BIN)mkenv

csv: $(BIN)csv

ee: $(BIN)ee

zipcmp: $(BIN)zipcmp

gitty: $(BIN)gitty

backup-logs: $(BIN)backup-logs

win-list: $(BIN)win-list

check_imports: $(DIST)check_imports

$(DIST)ggrep: $(STANDARD) $(LIB)ggrep.dart
	@dart compile exe -o $(DIST)ggrep bin/ggrep.dart

$(BIN)ggrep: $(DIST)ggrep
	cp $(DIST)ggrep $(BIN)ggrep

$(BIN)gitcheck: $(STANDARD) $(LIB)gitcheck.dart
	@dart compile exe -o $(BIN)gitcheck $(LIB)gitcheck.dart

$(DIST)check_imports: $(STANDARD) $(LIB)check_imports.dart
	@dart compile exe -o $(DIST)check_imports $(LIB)check_imports.dart

$(BIN)mkd: $(STANDARD) $(LIB)mkd.dart
	@dart compile exe -o $(BIN)mkd $(LIB)mkd.dart

$(BIN)csv: $(STANDARD) $(LIB)csv.dart $(CSV)reader.dart $(CSV)builder.dart
	@dart compile exe -o $(BIN)csv $(LIB)csv.dart

$(BIN)mkenv: $(STANDARD) $(LIB)makeenv.dart $(CLI)exec.dart $(CLI)util.dart $(CLI)mapper.dart $(SRC)envloader.dart
	@dart compile exe -o $(BIN)mkenv $(LIB)makeenv.dart

$(BIN)ee: $(STANDARD) $(LIB)exec_env.dart $(CLI)exec.dart $(CLI)util.dart $(CLI)mapper.dart $(SRC)envloader.dart
	@dart compile exe -o $(BIN)ee $(LIB)exec_env.dart

$(BIN)zipcmp: $(STANDARD) $(LIB)zipcmp.dart
	@dart compile exe -o $(BIN)zipcmp $(LIB)zipcmp.dart

$(BIN)gitty: $(STANDARD) $(LIB)gitty.dart $(CLI)picker.dart
	@dart compile exe -o $(BIN)gitty bin/gitty.dart

$(BIN)backup-logs: $(STANDARD) $(LIB)backup_logs.dart bin/backup_logs.dart
	@dart compile exe -o $(BIN)backup-logs bin/backup_logs.dart

$(BIN)win-list: $(STANDARD) $(LIB)win_list.dart $(CLI)picker.dart bin/win_list.dart
	@dart compile exe -o $(BIN)win-list bin/win_list.dart

build: ggrep gitcheck check_imports mkd mkenv ee csv zipcmp gitty backup-logs win-list
